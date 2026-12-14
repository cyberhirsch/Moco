import Foundation
import Network

/// Result of one PTP operation: response code, its parameters and whatever data the camera sent.
public struct PTPResult: Sendable, Equatable {
    public var code: UInt16
    public var params: [UInt32]
    public var data: Data

    public init(code: UInt16, params: [UInt32] = [], data: Data = Data()) {
        self.code = code
        self.params = params
        self.data = data
    }

    public var isOK: Bool { code == PTPResult.ok }

    public static let ok: UInt16 = 0x2001
    public static let sessionAlreadyOpen: UInt16 = 0x201E
    public static let accessDenied: UInt16 = 0x200F
    public static let deviceBusy: UInt16 = 0x2019
}

/// Something the camera reported on its own, on the event connection.
public struct PTPEvent: Sendable, Equatable {
    public var code: UInt16
    public var transaction: UInt32
    public var params: [UInt32]
}

/// Builds and reads PTP/IP packets (ISO 15740 over TCP). Everything is little-endian.
/// Each packet is a 32-bit length (header included), a 32-bit type and a payload.
public enum PTPIPPacket {
    public static let initCommandRequest: UInt32 = 1
    public static let initCommandAck: UInt32 = 2
    public static let initEventRequest: UInt32 = 3
    public static let initEventAck: UInt32 = 4
    public static let initFail: UInt32 = 5
    public static let operationRequest: UInt32 = 6
    public static let operationResponse: UInt32 = 7
    public static let event: UInt32 = 8
    public static let startData: UInt32 = 9
    public static let data: UInt32 = 10
    public static let cancel: UInt32 = 11
    public static let endData: UInt32 = 12
    public static let probeRequest: UInt32 = 13
    public static let probeResponse: UInt32 = 14

    public static func wrap(_ type: UInt32, _ payload: Data = Data()) -> Data {
        var out = Data()
        out.appendLE(UInt32(payload.count + 8))
        out.appendLE(type)
        out.append(payload)
        return out
    }

    /// `guid` identifies this computer to the camera; it is cut or zero-padded to 16 bytes.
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

    // MARK: reading (payload = the packet without its 8-byte header)

    /// Init-command acknowledgement: connection number, 16-byte camera id, camera name, version.
    public static func parseInitAck(_ payload: Data) -> (connection: UInt32, name: String)? {
        guard let connection = payload.le32(0) else { return nil }
        return (connection, payload.count > 20 ? payload.utf16String(from: 20) : "")
    }

    /// Operation response: code, transaction, then up to five parameters.
    public static func parseResponse(_ payload: Data) -> (code: UInt16, transaction: UInt32, params: [UInt32])? {
        guard let code = payload.le16(0), let transaction = payload.le32(2) else { return nil }
        return (code, transaction, words(payload, from: 6))
    }

    public static func parseEvent(_ payload: Data) -> PTPEvent? {
        guard let code = payload.le16(0), let transaction = payload.le32(2) else { return nil }
        return PTPEvent(code: code, transaction: transaction, params: words(payload, from: 6))
    }

    private static func words(_ payload: Data, from start: Int) -> [UInt32] {
        var out: [UInt32] = []
        var offset = start
        while let value = payload.le32(offset) {
            out.append(value)
            offset += 4
        }
        return out
    }

    /// Why the camera turned the connection down.
    public static func failReason(_ code: UInt32) -> String {
        switch code {
        case 1: return "the camera rejected this computer (reason 1). With Access Authen. off the computer has to be paired "
            + "with the camera first; with it on, connect with the user name and password instead."
        case 2: return "the camera is busy (reason 2). Another app or computer may already be connected to it."
        case 4: return "the camera did not accept this computer's id (reason 4)"
        default: return "the camera refused the connection (reason \(code))"
        }
    }
}

/// One PTP/IP session with a camera: a command connection and an event connection.
/// Operations run one at a time, in the order they were asked for.
public actor PTPIPClient {
    private let host: String
    private let port: UInt16
    private var command: NWConnection?
    private var events: NWConnection?
    private var eventLoop: Task<Void, Never>?
    private var eventHandler: (@Sendable (PTPEvent) -> Void)?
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

    /// Called for every event the camera sends. Set before `connect`.
    public func onEvent(_ handler: (@Sendable (PTPEvent) -> Void)?) {
        eventHandler = handler
    }

    /// Opens both connections and does the PTP/IP handshake.
    public func connect(guid: Data, name: String = "Moco", timeout: Duration = .seconds(8)) async throws {
        let command = try await open(timeout: timeout)
        self.command = command
        do {
            try await write(command, PTPIPPacket.initCommand(guid: guid, name: name))
            let (type, payload) = try await packet(command, timeout: timeout)
            if type == PTPIPPacket.initFail {
                throw LinkError(PTPIPPacket.failReason(payload.le32(0) ?? 0))
            }
            guard type == PTPIPPacket.initCommandAck, let ack = PTPIPPacket.parseInitAck(payload) else {
                throw LinkError("unexpected answer from the camera (packet type \(type))")
            }
            cameraName = ack.name

            let events = try await open(timeout: timeout)
            self.events = events
            try await write(events, PTPIPPacket.initEvent(connection: ack.connection))
            let (eventType, _) = try await packet(events, timeout: timeout)
            guard eventType == PTPIPPacket.initEventAck else {
                throw LinkError("the camera did not accept the event connection (packet type \(eventType))")
            }
            isOpen = true
            eventLoop = Task { await self.readEvents(events) }
        } catch {
            close()
            throw error
        }
    }

    public func close() {
        isOpen = false
        eventLoop?.cancel()
        eventLoop = nil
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
                    guard let response = PTPIPPacket.parseResponse(payload) else {
                        throw LinkError("short response from the camera")
                    }
                    return PTPResult(code: response.code, params: response.params, data: data)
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
        let once = Flag()
        let target = "\(host):\(port)"
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if once.raise() { done.resume() }
                case .failed(let error), .waiting(let error):
                    if once.raise() {
                        connection.cancel()
                        done.resume(throwing: LinkError("no connection to \(target) (\(error.localizedDescription))"))
                    }
                case .cancelled:
                    if once.raise() { done.resume(throwing: LinkError("no answer from \(target)")) }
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
                if let error {
                    done.resume(throwing: LinkError("could not send to the camera (\(error.localizedDescription))"))
                } else {
                    done.resume()
                }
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

    /// Reads one packet: its type and the payload after the 8-byte header. Without a timeout it waits for ever.
    private func packet(_ connection: NWConnection, timeout: Duration?) async throws -> (UInt32, Data) {
        let timedOut = Flag()
        let watchdog = timeout.map { limit in
            Task {
                try await Task.sleep(for: limit)
                _ = timedOut.raise()
                connection.cancel()
            }
        }
        defer { watchdog?.cancel() }
        do {
            let header = try await read(connection, 8)
            guard let length = header.le32(0), let type = header.le32(4), length >= 8, length < 64_000_000 else {
                throw LinkError("unreadable packet from the camera")
            }
            return (type, length > 8 ? try await read(connection, Int(length) - 8) : Data())
        } catch {
            if timedOut.isRaised, let timeout { throw LinkError("no answer from the camera within \(timeout)") }
            throw error
        }
    }

    /// Reads the event connection until it closes: hands events on and answers the camera's keep-alive probes.
    private func readEvents(_ connection: NWConnection) async {
        while !Task.isCancelled {
            guard let (type, payload) = try? await packet(connection, timeout: nil) else { return }
            switch type {
            case PTPIPPacket.event:
                if let event = PTPIPPacket.parseEvent(payload) { eventHandler?(event) }
            case PTPIPPacket.probeRequest:
                try? await write(connection, PTPIPPacket.wrap(PTPIPPacket.probeResponse))
            default:
                break
            }
        }
    }
}

/// A flag that can be raised once, from any thread.
final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var raised = false

    /// True for the caller that raised it, false if it was up already.
    func raise() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if raised { return false }
        raised = true
        return true
    }

    var isRaised: Bool {
        lock.lock()
        defer { lock.unlock() }
        return raised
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

    /// Lower-case hex with a space between bytes, for logs.
    var hex: String { map { String(format: "%02x", $0) }.joined(separator: " ") }
}
