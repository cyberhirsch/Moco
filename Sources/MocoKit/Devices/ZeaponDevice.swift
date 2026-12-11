import Foundation

public struct LogEntry: Sendable {
    public enum Direction: String, Sendable { case tx, rx, note }
    public let time: Date
    public let device: DeviceKind
    public let direction: Direction
    public let text: String
}

/// A slider or a PONS on a link: guarded sends, reply matching, jog and stop.
@MainActor
public final class ZeaponDevice {
    public let kind: DeviceKind
    public let link: Link
    /// Highest jog speed the guard lets through, in percent.
    public var maxJogPercent: Double = 100
    public var allowUnknown = false
    /// The vendor app waits 3 s for a reply and leaves 100 ms between queued commands.
    public var replyTimeout: Duration = .seconds(3)
    public var sendGap: Duration = .milliseconds(100)
    public var log: ((LogEntry) -> Void)?
    public var onUnsolicited: ((Frame) -> Void)?
    public private(set) var isOpen = false

    private var parser: any FrameParser
    private var waiters: [Waiter] = []
    /// Address -> last direction, for every axis this object set moving.
    private var moving: [UInt8: Int] = [:]

    fileprivate final class Waiter {
        let prefixes: [String]
        var continuation: CheckedContinuation<Frame?, Never>?
        var result: Frame?
        var done = false
        init(_ prefixes: [String]) { self.prefixes = prefixes }
    }

    public init(kind: DeviceKind, link: Link) {
        self.kind = kind
        self.link = link
        switch kind {
        case .slider: parser = SliderParser()
        case .pons: parser = PonsParser()
        }
    }

    public func open() async throws {
        link.onData = { [weak self] data in self?.receive(data) }
        try await link.open()
        isOpen = true
        note("connected")
    }

    public func close() async {
        await stopAll()
        await link.close()
        isOpen = false
        for waiter in waiters { finish(waiter, nil) }
        waiters.removeAll()
    }

    // MARK: sending

    /// The only path to the link. Every frame passes the safety guard here.
    public func send(_ body: Bytes, addr: UInt8? = nil) async throws {
        let wire = try Zeapon.frame(kind, addr: kind == .slider ? (addr ?? 0) : nil, body: body)
        try SafetyGuard.check(kind, wire: wire, maxSpeed: Zeapon.jogSpeed(kind, percent: maxJogPercent),
                              allowUnknown: allowUnknown)
        log?(LogEntry(time: Date(), device: kind, direction: .tx, text: wire.spacedHex))
        try await link.write(wire)
    }

    /// Sends and waits for a frame whose body starts with one of the hex prefixes. Nil on timeout.
    public func ask(_ body: Bytes, expect prefixes: [String], addr: UInt8? = nil,
                    timeout: Duration? = nil) async throws -> Frame? {
        let waiter = Waiter(prefixes)
        waiters.append(waiter)
        do {
            try await send(body, addr: addr)
        } catch {
            waiters.removeAll { $0 === waiter }
            throw error
        }
        let frame = await wait(waiter, timeout: timeout ?? replyTimeout)
        if frame == nil { note("no reply to \(body.hex)") }
        try? await Task.sleep(for: sendGap)
        return frame
    }

    /// A registered interest in a frame. Arm it BEFORE sending the command that causes the
    /// frame, so a fast answer is not missed.
    public final class Expectation {
        fileprivate let waiter: Waiter
        fileprivate init(_ waiter: Waiter) { self.waiter = waiter }
    }

    public func arm(_ prefixes: [String]) -> Expectation {
        let waiter = Waiter(prefixes)
        waiters.append(waiter)
        return Expectation(waiter)
    }

    /// Waits for an armed event, such as "run reached its end". Nil on timeout.
    public func result(of expectation: Expectation, timeout: Duration) async -> Frame? {
        await wait(expectation.waiter, timeout: timeout)
    }

    public func cancel(_ expectation: Expectation) {
        finish(expectation.waiter, nil)
    }

    private func wait(_ waiter: Waiter, timeout: Duration) async -> Frame? {
        if waiter.done { return waiter.result }
        let timer = Task { @MainActor [weak self] in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled else { return }
            self?.finish(waiter, nil)
        }
        let frame: Frame? = await withCheckedContinuation { continuation in
            if waiter.done {
                continuation.resume(returning: waiter.result)
            } else {
                waiter.continuation = continuation
            }
        }
        timer.cancel()
        return frame
    }

    private func finish(_ waiter: Waiter, _ frame: Frame?) {
        guard !waiter.done else { return }
        waiter.done = true
        waiter.result = frame
        waiters.removeAll { $0 === waiter }
        waiter.continuation?.resume(returning: frame)
        waiter.continuation = nil
    }

    private func receive(_ data: Bytes) {
        for frame in parser.feed(data) {
            let shown = (frame.addr.map { Bytes([$0]).hex + " | " } ?? "") + frame.body.spacedHex
            log?(LogEntry(time: Date(), device: kind, direction: .rx, text: shown))
            let hex = frame.body.hex
            if let waiter = waiters.first(where: { w in w.prefixes.contains(where: { hex.hasPrefix($0) }) }) {
                finish(waiter, frame)
            } else {
                onUnsolicited?(frame)
            }
        }
    }

    private func note(_ text: String) {
        log?(LogEntry(time: Date(), device: kind, direction: .note, text: text))
    }

    // MARK: axes

    /// Starts or updates a jog. `addr` is 1 or 2 on the slider and ignored on the PONS.
    public func jog(addr: UInt8, direction: Int, speed: Int) async throws {
        moving[kind == .slider ? addr : 0] = direction
        try await send(Body.jog(direction: direction, speed: speed), addr: addr)
    }

    /// Stops the axis. Returns its 4-byte position, or nil without a reply.
    public func stop(addr: UInt8, direction: Int? = nil) async throws -> Bytes? {
        let key: UInt8 = kind == .slider ? addr : 0
        let dir = direction ?? moving[key] ?? 1
        moving[key] = nil
        let prefix = (kind == .slider && addr == 1) ? "03" : "02"
        guard let frame = try await ask(Body.stop(direction: dir), expect: [prefix], addr: addr),
              frame.body.count >= 5 else { return nil }
        return Bytes(frame.body[1..<5])
    }

    /// Emergency stop for everything this object set moving. Never throws.
    public func stopAll() async {
        guard isOpen else { return }
        let all = moving
        moving.removeAll()
        for (addr, direction) in all {
            if let body = try? Body.stop(direction: direction) {
                try? await send(body, addr: addr)
            }
        }
    }

    // MARK: queries

    public struct Info: Equatable, Sendable {
        public var firmware: String?
        public var status: String?
        public var battery: Int?
    }

    public func info() async throws -> Info {
        var info = Info()
        if let frame = try await ask(Body.firmware, expect: ["fe04"]), frame.body.count >= 5 {
            // Each byte reads as two decimal digits: 01 04 05 = 1.4.5
            info.firmware = frame.body[2..<5].map { String(Int(String($0, radix: 16)) ?? Int($0)) }.joined(separator: ".")
        }
        if let frame = try await ask(Body.status, expect: ["08"]) {
            info.status = frame.body.hex
        }
        let battery = kind == .slider ? Body.batterySlider : Body.batteryPons
        if let frame = try await ask(battery, expect: [battery.hex]), frame.body.count >= 3 {
            info.battery = Int(frame.body[2])          // GAP(battery): plain percent assumed
        }
        return info
    }
}
