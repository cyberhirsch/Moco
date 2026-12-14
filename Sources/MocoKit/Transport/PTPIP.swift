import Foundation
import Network

/// Result of one PTP operation: response code, its parameters and whatever data the camera sent.
public struct PTPResult: Sendable {
    public var code: UInt16
    public var params: [UInt32]
    public var data: Data

    public var isOK: Bool { code == 0x2001 }
}

/// Builds and reads PTP/IP packets (ISO 15740 over TCP). Everything is little-endian.
public enum PTPIPPacket {
    public static let initCommandRequest: UInt32 = 1
    public static let initCommandAck: UInt32 = 2
    public static let initEventRequest: UInt32 = 3
    public static let initEventAck: UInt32 = 4
    public static let initFail: UInt32 = 5
    public static let operationRequest: UInt32 = 6
    public static let operationResponse: UInt32 = 7
    public static let startData: UInt32 = 9
    public static let data: UInt32 = 10
    public static let endData: UInt32 = 12

    public static func wrap(_ type: UInt32, _ payload: Data) -> Data {
        var out = Data()
        out.appendLE(UInt32(payload.count + 8))
        out.appendLE(type)
        out.append(payload)
        return out
    }

    public static func initCommand(guid: Data, name: String) -> Data {
        var payload = Data(guid.prefix(16))
        payload.append(Data(count: 16 - payload.count))
        for unit in name.utf16 { payload.appendLE(unit) }
        payload.appendLE(UInt16(0))
        payload.appendLE(UInt32(0x0001_0000))             // protocol version 1.0
        return wrap(initCommandRequest, payload)
    }

    public static func initEvent(connection: UInt32) -> Data {
        var payload = Data()
        payload.appendLE(connection)
        return wrap(initEventRequest, payload)
    }

    /// `sendsData` is true when a data phase from this side follows.
    public static func operation(code: UInt16, transaction: UInt32, params: [UInt32], sendsData: Bool) -> Data {
        var payload = Data()
        payload.appendLE(UInt32(sendsData ? 2 : 1))
        payload.appendLE(code)
        payload.appendLE(transaction)
        for param in params { payload.appendLE(param) }
        return wrap(operationRequest, payload)
    }

    /// The three packets of an outgoing data phase.
    public static func dataPhase(transaction: UInt32, _ body: Data) -> Data {
        var start = Data()
        start.appendLE(transaction)
        start.appendLE(UInt64(body.count))
        var chunk = Data()
        chunk.appendLE(transaction)
        chunk.append(body)
        var end = Data()
        end.appendLE(transaction)
        return wrap(startData, start) + wrap(data, chunk) + wrap(endData, end)
    }
}

/// One PTP/IP session with a camera: a command connection and an event connection.
/// Operations run one at a time, in the order they were asked for.
public actor PTPIPClient {
    private let host: String
    private let port: UInt16
    private var command: NWConnection?
    private var events: NWConnection?
    private var transaction: UInt32 = 0
    private var busy = false
    private var queue: [CheckedContinuation<Void, Never>] = []
    private let dispatch = DispatchQueue(label: "moco.ptpip")
    public private(set) var cameraName = ""
    public private(set) var isOpen = false

    public init(host: String, port: UInt16 = 15740) {
        self.host = host
        self.port = port
    }

    /// Opens both connections and does the PTP/IP handshake.
    public func connect(name: String = "Moco", timeout: Duration = .seconds(8)) async throws {
        let command = try await open(timeout: timeout)
        self.command = command
        do {
            let guid = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
            try await write(command, PTPIPPacket.initCommand(guid: guid, name: name))
            let (type, payload) = try await packet(command, timeout: timeout)
            if type == PTPIPPacket.initFail {
                throw LinkError("the camera refused the connection (reason \(payload.le32(0) ?? 0)). "
                                + "Check that remote shooting over the network is switched on in the camera.")
            }
            guard type == PTPIPPacket.initCommandAck, let connection = payload.le32(0) else {
                throw LinkError("unexpected answer from the camera (packet type \(type))")
            }
            cameraName = payload.count > 20 ? payload.utf16String(from: 20) : ""

            let events = try await open(timeout: timeout)
            self.events = events
            try await write(events, PTPIPPacket.initEvent(connection: connection))
            let (eventType, _) = try await packet(events, timeout: timeout)
            guard eventType == PTPIPPacket.initEventAck else {
                throw LinkError("the camera did not accept the event connection (packet type \(eventType))")
            }
            isOpen = true
            drain(events)
        } catch {
            close()
            throw error
        }
    }

    public func close() {
        isOpen = false
        command?.cancel()
        events?.cancel()
        command = nil
        events = nil
    }

    /// Runs one operation. `send` is the outgoing data phase, if the operation has one.
    public func run(_ code: UInt16, _ params: [UInt32] = [], send: Data? = nil,
                    timeout: Duration = .seconds(5)) async throws -> PTPResult {
        await lock()
        defer { unlock() }
        guard isOpen, let command else { throw LinkError("camera is not connected") }
        transaction &+= 1
        var out = PTPIPPacket.operation(code: code, transaction: transaction, params: params, sendsData: send != nil)
        if let send { out += PTPIPPacket.dataPhase(transaction: transaction, send) }
        do {
            try await write(command, out)
            var data = Data()
            while true {
                let (type, payload) = try await packet(command, timeout: timeout)
                switch type {
                case PTPIPPacket.data, PTPIPPacket.endData:
                    data.append(payload.dropFirst(4))
                case PTPIPPacket.operationResponse:
                    guard let code = payload.le16(0) else { throw LinkError("short response from the camera") }
                    var params: [UInt32] = []
                    var offset = 6
                    while let value = payload.le32(offset) {
                        params.append(value)
                        offset += 4
                    }
                    return PTPResult(code: code, params: params, data: data)
                default:
                    continue                                // start-data, probes, cancels
                }
            }
        } catch {
            close()                                         // the stream is out of step after a failure
            throw error
        }
    }

    // MARK: plumbing

    private func lock() async {
        if busy {
            await withCheckedContinuation { queue.append($0) }
        } else {
            busy = true
        }
    }

    private func unlock() {
        if queue.isEmpty { busy = false } else { queue.removeFirst().resume() }
    }

    private func open(timeout: Duration) async throws -> NWConnection {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { throw LinkError("bad port \(port)") }
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: NWParameters(tls: nil, tcp: tcp))
        let watchdog = Task {
            try await Task.sleep(for: timeout)
            connection.cancel()
        }
        defer { watchdog.cancel() }
        let once = Once()
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if once.fire() { done.resume() }
                case .failed(let error), .waiting(let error):
                    if once.fire() {
                        connection.cancel()
                        done.resume(throwing: LinkError("no connection to \(self.host):\(self.port) (\(error.localizedDescription))"))
                    }
                case .cancelled:
                    if once.fire() { done.resume(throwing: LinkError("no answer from \(self.host):\(self.port)")) }
                default:
                    break
                }
            }
            connection.start(queue: dispatch)
        }
        connection.stateUpdateHandler = nil
        return connection
    }

    private func write(_ connection: NWConnection, _ data: Data) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { done.resume(throwing: error) } else { done.resume() }
            })
        }
    }

    private func read(_ connection: NWConnection, _ count: Int) async throws -> Data {
        var out = Data()
        while out.count < count {
            let want = count - out.count
            let chunk: Data = try await withCheckedThrowingContinuation { done in
                connection.receive(minimumIncompleteLength: 1, maximumLength: want) { data, _, _, error in
                    if let data, !data.isEmpty {
                        done.resume(returning: data)
                    } else {
                        done.resume(throwing: LinkError(error.map { "connection to the camera lost (\($0.localizedDescription))" }
                                                        ?? "the camera closed the connection"))
                    }
                }
            }
            out.append(chunk)
        }
        return out
    }

    /// Reads one packet: its type and the payload after the 8-byte header.
    private func packet(_ connection: NWConnection, timeout: Duration) async throws -> (UInt32, Data) {
        let watchdog = Task {
            try await Task.sleep(for: timeout)
            connection.cancel()
        }
        defer { watchdog.cancel() }
        let header = try await read(connection, 8)
        guard let length = header.le32(0), let type = header.le32(4), length >= 8, length < 64_000_000 else {
            throw LinkError("unreadable packet from the camera")
        }
        return (type, length > 8 ? try await read(connection, Int(length) - 8) : Data())
    }

    /// Events are not used yet; they are read so the camera's buffer does not fill.
    private nonisolated func drain(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, done, error in
            guard let self, data != nil, !done, error == nil else { return }
            self.drain(connection)
        }
    }
}

private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var fired = false
    func fire() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if fired { return false }
        fired = true
        return true
    }
}

extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }

    /// Unsigned little-endian integer of `size` bytes at `offset` from the start, nil past the end.
    func le(_ offset: Int, size: Int) -> UInt64? {
        guard offset >= 0, size > 0, size <= 8, offset + size <= count else { return nil }
        var value: UInt64 = 0
        for index in 0..<size {
            value |= UInt64(self[startIndex + offset + index]) << (8 * UInt64(index))
        }
        return value
    }

    func le16(_ offset: Int) -> UInt16? { le(offset, size: 2).map { UInt16($0) } }
    func le32(_ offset: Int) -> UInt32? { le(offset, size: 4).map { UInt32($0) } }

    /// NUL-terminated UTF-16LE text starting at `offset`.
    func utf16String(from offset: Int) -> String {
        var units: [UInt16] = []
        var at = offset
        while let unit = le16(at), unit != 0 {
            units.append(unit)
            at += 2
        }
        return String(decoding: units, as: UTF16.self)
    }
}
