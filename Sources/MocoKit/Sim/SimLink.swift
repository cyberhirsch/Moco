import Foundation

/// Simulated slider or PONS.
///
/// It answers the way docs/PROTOCOL.md says the vendor app EXPECTS the devices to answer.
/// Where the real behaviour is unknown the simulator makes something up; those places are
/// marked GAP. Passing against the simulator proves the app is self-consistent, not that
/// the real device agrees.
@MainActor
public final class SimLink: Link {
    public final class SimAxis {
        public var position: Double          // steps
        public var velocity: Double = 0      // steps per second
        var updated: TimeInterval
        public var points: [Int: (speed: Int, step: Bytes)] = [:]
        let stepsPerSpeedUnit: Double
        let range: ClosedRange<Double>
        var arrival: (target: Double, at: TimeInterval)?

        init(position: Double, stepsPerSpeedUnit: Double, range: ClosedRange<Double>, now: TimeInterval) {
            self.position = position
            self.stepsPerSpeedUnit = stepsPerSpeedUnit
            self.range = range
            self.updated = now
        }

        func settle(_ now: TimeInterval) {
            if let arrival, now >= arrival.at {
                position = arrival.target
                velocity = 0
                self.arrival = nil
            } else {
                position += velocity * (now - updated)
            }
            if position <= range.lowerBound { position = range.lowerBound; if velocity < 0 { velocity = 0 } }
            if position >= range.upperBound { position = range.upperBound; if velocity > 0 { velocity = 0 } }
            updated = now
        }

        func step(_ now: TimeInterval) -> Bytes {
            settle(now)
            return be32(UInt32(max(0, position.rounded())))   // GAP(step-order): unsigned big-endian
        }

        func travel(to target: Double, over seconds: Double, now: TimeInterval) {
            settle(now)
            velocity = seconds > 0 ? (target - position) / seconds : 0
            arrival = (target, now + seconds)
        }
    }

    public let kind: DeviceKind
    public var onData: ((Bytes) -> Void)?
    public var replyDelay: Duration = .milliseconds(20)
    /// False to behave like the real devices measured so far: every position field is the placeholder.
    public var reportsPosition = true
    /// GAP(back-to-start): fixed travel time to the first point.
    public var travelTime: Double = 0.4
    public private(set) var written: [Bytes] = []
    public private(set) var ignored: [String] = []
    public private(set) var isOpen = false
    /// Slider: 1 = slide, 2 = pan. PONS: 0 = its single axis.
    public let axes: [UInt8: SimAxis]
    private let now: () -> TimeInterval
    private var pending: [Task<Void, Never>] = []

    public init(kind: DeviceKind, now: @escaping () -> TimeInterval = { Date().timeIntervalSinceReferenceDate }) {
        self.kind = kind
        self.now = now
        let t = now()
        // GAP(units), GAP(limits), GAP(speed-unit): invented so the demo rig feels plausible.
        switch kind {
        case .slider:
            axes = [
                1: SimAxis(position: 100_000, stepsPerSpeedUnit: 100, range: 0...1_200_000, now: t),
                2: SimAxis(position: 1_000_000, stepsPerSpeedUnit: 3, range: 982_000...1_018_000, now: t),
            ]
        case .pons:
            axes = [0: SimAxis(position: 1_000_000, stepsPerSpeedUnit: 3, range: 995_500...1_004_500, now: t)]
        }
    }

    public func open() async throws { isOpen = true }

    public func close() async {
        isOpen = false
        pending.forEach { $0.cancel() }
        pending.removeAll()
    }

    // MARK: replies

    private func reply(_ addr: UInt8, _ body: Bytes, after seconds: Double? = nil) {
        let wire: Bytes
        switch kind {
        case .slider: wire = [addr] + body + Zeapon.terminator      // GAP(reply-addr): 00 on device replies
        case .pons: wire = body + Bytes(repeating: 0, count: max(0, Zeapon.ponsFrameLength - body.count))
        }
        let delay = seconds.map { Duration.milliseconds(Int($0 * 1000)) } ?? replyDelay
        let task = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, self.isOpen else { return }
            self.onData?(wire)
        }
        pending.append(task)
        if pending.count > 64 { pending.removeFirst(32) }
    }

    private func positionReply(_ addr: UInt8, _ axis: SimAxis) {
        reply(addr, [addr == 1 ? 0x03 : 0x02] + (reportsPosition ? axis.step(now()) : Rig.placeholderStep))
    }

    // MARK: incoming

    public func write(_ wire: Bytes) async throws {
        guard isOpen else { throw LinkError("simulated link is closed") }
        written.append(wire)
        let addr: UInt8
        let body: Bytes
        switch kind {
        case .slider:
            guard wire.count >= 5, Bytes(wire.suffix(3)) == Zeapon.terminator else { ignored.append(wire.hex); return }
            addr = wire[0]
            body = Bytes(wire[1..<(wire.count - 3)])
        case .pons:
            guard wire.count == Zeapon.ponsFrameLength else { ignored.append(wire.hex); return }
            addr = 0
            body = wire
        }
        let hex = body.hex
        let axis: SimAxis? = kind == .pons ? axes[0] : (addr == 0 ? nil : axes[addr])
        let t = now()

        if let axis, hex.hasPrefix("02"), body.count >= 5 {                         // jog / stop
            axis.settle(t)
            axis.arrival = nil
            let speed = Double(Int(body[3]) << 8 | Int(body[4]))
            if speed == 0 {
                axis.velocity = 0
                positionReply(addr, axis)
            } else {
                axis.velocity = (body[1] == 1 ? 1 : -1) * speed * axis.stepsPerSpeedUnit   // GAP(direction)
            }
        } else if let axis, body[0] & 0xf0 == 0x10, body[0] != 0x1f, body.count >= 8 {   // create point
            axis.points[Int(body[0] & 0x0f)] = (Int(body[2]) * 24, Bytes(body[3..<7]))
            reply(addr, Bytes(hex: "100100"))
        } else if let axis, hex.hasPrefix("03"), body.count >= 2 {                   // read point
            let point = axis.points[Int(body[1]) - 1] ?? (0, Bytes(repeating: 0, count: 4))
            reply(addr, [0x03, body[1], 0x01] + be16(point.speed) + point.step)
        } else if axis != nil, hex.hasPrefix("0101") {                               // point speed
            if body.count >= 4 {
                let speed = Int(body[2]) << 8 | Int(body[3])
                for index in axis!.points.keys { axis!.points[index]!.speed = speed }
            }
            reply(addr, Bytes(hex: "010100"))
        } else if hex.hasPrefix("fe04") {
            reply(0, Bytes(hex: kind == .slider ? "fe04010405" : "fe04010002"))
        } else if hex.hasPrefix("0800") {
            reply(0, Bytes(hex: "0800"))
        } else if hex.hasPrefix("fe07") {
            reply(0, Bytes(hex: "fe070164"))
        } else if hex.hasPrefix("fd02") || hex.hasPrefix("fe02") {
            reply(0, Bytes(body[..<2]) + [kind == .slider ? 82 : 64])              // GAP(battery): plain percent
        } else if hex.hasPrefix("400402") {
            reply(0, Bytes(hex: "40040201"))
        } else if hex.hasPrefix("8001") || hex.hasPrefix("8006") {
            reply(0, Bytes(body[..<2]))                                              // GAP(link-handshake): echoed
        } else if hex.hasPrefix("3007") {
            reply(0, Bytes(hex: "3001") + be32(UInt32(runDuration() * 1000)) + Bytes(repeating: 0, count: 4))
        } else if hex.hasPrefix("3001") || hex.hasPrefix("3002") {
            // linked-mode mapping: accepted, no reply
        } else if hex.hasPrefix("350400") {
            travelAll(toPoint: 0, over: travelTime, then: Bytes(hex: "350100"))      // GAP(back-to-start)
        } else if hex.hasPrefix("3501") || hex.hasPrefix("3502"), body.count >= 3 {
            if body[2] == 1 || body[2] == 5 {
                travelAll(toPoint: max(pointCount() - 1, 0), over: runDuration(), then: Bytes(hex: "1401"))
            } else {
                for axis in axes.values { axis.settle(t); axis.arrival = nil; axis.velocity = 0 }
            }
        } else if hex.hasPrefix("00"), body.count >= 3 {
            if body[0] == 0, body[1] == 0, body[2] == 0 {                            // clean points
                for key in axes.keys.sorted() {
                    axes[key]!.points.removeAll()
                    positionReply(kind == .slider ? key : 0, axes[key]!)
                }
            } else {                                                                 // go to point AA
                travelAll(toPoint: Int(body[1]) - 1, over: travelTime, then: nil)
            }
        } else {
            ignored.append(wire.hex)
        }
    }

    private func pointCount() -> Int {
        axes.values.map { $0.points.count }.max() ?? 0
    }

    /// GAP(play-time): slowest axis at its point speed, straight line from first to last point.
    public func runDuration() -> Double {
        var longest = 0.2
        let last = pointCount() - 1
        guard last >= 1 else { return longest }
        for axis in axes.values {
            guard let a = axis.points[0], let b = axis.points[last] else { continue }
            let distance = abs(Self.steps(b.step) - Self.steps(a.step))
            let speed = Double(max(b.speed, 1)) * axis.stepsPerSpeedUnit
            longest = max(longest, distance / speed)
        }
        return longest
    }

    private func travelAll(toPoint index: Int, over seconds: Double, then done: Bytes?) {
        let t = now()
        for axis in axes.values {
            if let point = axis.points[index] {
                axis.travel(to: Self.steps(point.step), over: seconds, now: t)
            }
        }
        if let done { reply(0, done, after: seconds) }
    }

    static func steps(_ step: Bytes) -> Double {
        Double(step.reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
    }
}
