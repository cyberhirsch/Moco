import Foundation
import Network
@testable import MocoKit

/// A PTP/IP server on localhost that behaves like the public descriptions of a Sony body say it
/// should: handshake, all-properties list, set value, button presses, events, live view.
/// It proves that `SonyPTPCamera` and this fake agree with each other, not that a real camera agrees.
final class FakeSonyCamera: @unchecked Sendable {
    struct Operation: Equatable {
        var code: UInt16
        var params: [UInt32]
        var data: Data
    }

    /// Raw property values, as the camera would hold them.
    struct State {
        var shutter: UInt32 = 0x0001_0032                     // 1/50
        var aperture: UInt16 = 280
        var iso: UInt32 = 800
        var whiteBalanceMode: UInt16 = 0x0002                 // auto
        var kelvin: UInt16 = 5600
        var recording: UInt8 = 0
        var focusMode: UInt16 = 0x0001                        // manual focus
        /// The lens position the camera reports, 0...100.
        var focusPosition: UInt8 = 57
        /// Whether the lens follows focus steps, and whether "farther" raises the reported position.
        var focusMoves = true
        var farRaisesPosition = true
        /// Which way of moving focus this body obeys; the others are accepted and do nothing.
        var focusObeys = SonyPTPCamera.FocusMethod.notch
        /// Protocol version answered in the handshake: 300 sends two choice lists, 200 one.
        var version: UInt16 = 300
        /// Answer to the first few GetExtDeviceInfo requests, as a busy camera gives.
        var busyAnswers = 0
        /// Refuse the connection with this PTP/IP reason instead of acknowledging it.
        var failReason: UInt32?
        var sendCaptureEvent = true
    }

    static let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x01, 0x02, 0x03, 0xFF, 0xD9])

    let port: UInt16
    private let listener: NWListener
    private let queue = DispatchQueue(label: "fake-sony")
    private let lock = NSLock()
    private var _state = State()
    private var _operations: [Operation] = []
    private var eventConnection: NWConnection?
    private var connections: [NWConnection] = []

    var state: State {
        get { lock.lock(); defer { lock.unlock() }; return _state }
        set { lock.lock(); _state = newValue; lock.unlock() }
    }

    /// Every operation the client ran, in order, without the periodic property polls.
    var operations: [Operation] {
        lock.lock(); defer { lock.unlock() }
        return _operations.filter { $0.code != Sony.getAllProperties }
    }

    init(state: State = State()) async throws {
        _state = state
        let listener = try NWListener(using: .tcp, on: .any)
        self.listener = listener
        let ready = Flag()
        let port: UInt16 = try await withCheckedThrowingContinuation { done in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if ready.raise() { done.resume(returning: listener.port?.rawValue ?? 0) }
                case .failed(let error):
                    if ready.raise() { done.resume(throwing: error) }
                default:
                    break
                }
            }
            listener.newConnectionHandler = { _ in }
            listener.start(queue: DispatchQueue(label: "fake-sony-listen"))
        }
        self.port = port
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
    }

    func stop() {
        listener.cancel()
        lock.lock()
        let open = connections
        connections = []
        lock.unlock()
        open.forEach { $0.cancel() }
    }

    /// Drops every connection without a word, as a camera that is switched off does.
    func cutConnections() {
        lock.lock()
        let open = connections
        connections = []
        lock.unlock()
        open.forEach { $0.cancel() }
    }

    // MARK: connections

    private func accept(_ connection: NWConnection) {
        lock.lock()
        connections.append(connection)
        lock.unlock()
        connection.start(queue: queue)
        receive(connection, Session())
    }

    /// Per-connection state: bytes not yet parsed, and an operation waiting for its data phase.
    private final class Session {
        var buffer = Data()
        var pending: (code: UInt16, transaction: UInt32, params: [UInt32])?
        var incoming = Data()
    }

    private func receive(_ connection: NWConnection, _ session: Session) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, error in
            guard let self, let data, !data.isEmpty else { return }
            session.buffer.append(data)
            while let length = session.buffer.le32(0), length >= 8, session.buffer.count >= Int(length) {
                let type = session.buffer.le32(4) ?? 0
                let payload = Data(session.buffer.dropFirst(8).prefix(Int(length) - 8))
                session.buffer = Data(session.buffer.dropFirst(Int(length)))
                self.handle(type, payload, connection, session)
            }
            if !done, error == nil { self.receive(connection, session) }
        }
    }

    private func send(_ connection: NWConnection, _ data: Data) {
        connection.send(content: data, completion: .contentProcessed { _ in })
    }

    private func handle(_ type: UInt32, _ payload: Data, _ connection: NWConnection, _ session: Session) {
        switch type {
        case PTPIPPacket.initCommandRequest:
            if let reason = state.failReason {
                var body = Data()
                body.appendLE(reason)
                send(connection, PTPIPPacket.wrap(PTPIPPacket.initFail, body))
                return
            }
            var body = Data()
            body.appendLE(UInt32(1))                              // connection number
            body.append(Data(repeating: 0xCA, count: 16))         // camera id
            for unit in "ILCE-7CM2".utf16 { body.appendLE(unit) }
            body.appendLE(UInt16(0))
            body.appendLE(UInt32(0x0001_0000))
            send(connection, PTPIPPacket.wrap(PTPIPPacket.initCommandAck, body))
        case PTPIPPacket.initEventRequest:
            lock.lock()
            eventConnection = connection
            lock.unlock()
            send(connection, PTPIPPacket.wrap(PTPIPPacket.initEventAck))
        case PTPIPPacket.operationRequest:
            guard let phase = payload.le32(0), let code = payload.le16(4), let transaction = payload.le32(6) else { return }
            var params: [UInt32] = []
            var at = 10
            while let value = payload.le32(at) {
                params.append(value)
                at += 4
            }
            if phase == 2 {
                session.pending = (code, transaction, params)
                session.incoming = Data()
            } else {
                run(code, transaction, params, Data(), connection)
            }
        case PTPIPPacket.data:
            session.incoming.append(payload.dropFirst(4))
        case PTPIPPacket.endData:
            session.incoming.append(payload.dropFirst(4))
            if let pending = session.pending {
                session.pending = nil
                run(pending.code, pending.transaction, pending.params, session.incoming, connection)
            }
        default:
            break
        }
    }

    // MARK: operations

    private func run(_ code: UInt16, _ transaction: UInt32, _ params: [UInt32], _ data: Data, _ connection: NWConnection) {
        lock.lock()
        _operations.append(Operation(code: code, params: params, data: data))
        lock.unlock()
        var answer = PTPResult.ok
        var out: Data?
        switch code {
        case Sony.openSession, Sony.closeSession, Sony.connect:
            break
        case Sony.getExtDeviceInfo:
            if state.busyAnswers > 0 {
                state.busyAnswers -= 1
                answer = PTPResult.deviceBusy
            } else {
                out = deviceInfo()
            }
        case Sony.getAllProperties:
            out = propertyList()
        case Sony.setValue:
            answer = set(UInt16(truncatingIfNeeded: params.first ?? 0), data) ? PTPResult.ok : 0x201C
        case Sony.control:
            press(UInt16(truncatingIfNeeded: params.first ?? 0), data)
        case Sony.getObjectInfo:
            out = Data(count: 52)
        case Sony.getObject:
            out = liveView()
        default:
            answer = 0x2005                                       // operation not supported
        }
        var reply = Data()
        if let out {
            var start = Data()
            start.appendLE(transaction)
            start.appendLE(UInt64(out.count))
            var chunk = Data()
            chunk.appendLE(transaction)
            chunk.append(out)
            var end = Data()
            end.appendLE(transaction)
            reply += PTPIPPacket.wrap(PTPIPPacket.startData, start) + PTPIPPacket.wrap(PTPIPPacket.data, chunk)
                + PTPIPPacket.wrap(PTPIPPacket.endData, end)
        }
        var response = Data()
        response.appendLE(answer)
        response.appendLE(transaction)
        reply += PTPIPPacket.wrap(PTPIPPacket.operationResponse, response)
        send(connection, reply)
    }

    private func set(_ code: UInt16, _ data: Data) -> Bool {
        var next = state
        switch (code, data.count) {
        case (Sony.shutter, 4): next.shutter = data.le32(0) ?? 0
        case (Sony.iso, 4): next.iso = data.le32(0) ?? 0
        case (Sony.aperture, 2): next.aperture = data.le16(0) ?? 0
        case (Sony.whiteBalanceMode, 2): next.whiteBalanceMode = data.le16(0) ?? 0
        case (Sony.focusAbsoluteSet, 2):
            if next.focusObeys == .absolute, next.focusMode == 1, next.focusMoves {
                next.focusPosition = UInt8(min((Int(data.le16(0) ?? 0) + 5) / 10, 100))
            }
        case (Sony.colourTemperature, 2):
            guard next.whiteBalanceMode == 0x8012 else { return false }
            next.kelvin = data.le16(0) ?? 0
        default: return false
        }
        state = next
        return true
    }

    private func press(_ code: UInt16, _ data: Data) {
        let down = data.le16(0) == 2
        if code == Sony.focusAdjust, let raw = data.le16(0) {
            if state.focusObeys == .notch { moveFocus(Int(Int16(bitPattern: raw))) }
            return
        }
        if code == Sony.focusNearButton || code == Sony.focusFarButton {
            if down, state.focusObeys == .buttons { moveFocus(code == Sony.focusFarButton ? 1 : -1) }
            return
        }
        if code == Sony.movieButton, down {
            state.recording = state.recording == 1 ? 0 : 1
        }
        if code == Sony.release, down, state.sendCaptureEvent {
            lock.lock()
            let events = eventConnection
            lock.unlock()
            var body = Data()
            body.appendLE(Sony.eventCaptured)
            body.appendLE(UInt32(0xFFFF_FFFF))
            body.appendLE(UInt32(1))
            if let events { send(events, PTPIPPacket.wrap(PTPIPPacket.event, body)) }
        }
    }

    private func moveFocus(_ step: Int) {
        guard state.focusMode == 1, state.focusMoves else { return }
        let signed = step * (state.farRaisesPosition ? 1 : -1)
        state.focusPosition = UInt8(min(max(Int(state.focusPosition) + signed, 0), 100))
    }

    // MARK: data the camera sends

    private func deviceInfo() -> Data {
        var out = Data()
        out.appendLE(state.version)
        let properties = [Sony.whiteBalanceMode, Sony.aperture, Sony.shutter, Sony.colourTemperature,
                          Sony.recordingState, Sony.iso]
        out.appendLE(UInt32(properties.count))
        properties.forEach { out.appendLE($0) }
        let controls = [Sony.remoteTouch, Sony.afAreaPosition, Sony.halfPress, Sony.release, Sony.movieButton, Sony.focusAdjust,
                        Sony.focusNearButton, Sony.focusFarButton]
        out.appendLE(UInt32(controls.count))
        controls.forEach { out.appendLE($0) }
        return out
    }

    /// The all-properties list in the layout of the protocol version in `state`.
    func propertyList() -> Data {
        let s = state
        let twoLists = s.version >= 300
        var out = Data()
        var count: UInt64 = 0

        func entry<T: FixedWidthInteger>(_ code: UInt16, type: UInt16, settable: Bool, enabled: UInt8,
                                         value: T, choices: [T] = [], range: [T] = []) {
            count += 1
            out.appendLE(code)
            out.appendLE(type)
            out.append(settable ? 1 : 0)
            out.append(enabled)
            out.appendLE(T(0))                                    // default value
            out.appendLE(value)
            if !choices.isEmpty {
                out.append(2)
                for _ in 0..<(twoLists ? 2 : 1) {
                    out.appendLE(UInt16(choices.count))
                    choices.forEach { out.appendLE($0) }
                }
            } else if range.count == 3 {
                out.append(1)
                range.forEach { out.appendLE($0) }
            } else {
                out.append(0)
            }
        }

        entry(Sony.whiteBalanceMode, type: 4, settable: true, enabled: 1, value: s.whiteBalanceMode,
              choices: [UInt16(0x0002), 0x0004, 0x8012])
        entry(Sony.aperture, type: 4, settable: true, enabled: 1, value: s.aperture,
              choices: [UInt16(180), 200, 280, 400, 560, 800])
        entry(Sony.shutter, type: 6, settable: true, enabled: 1, value: s.shutter,
              choices: [UInt32(0x0001_0019), 0x0001_0032, 0x0001_0064, 0x0001_00C8, 0x000A_000A, 0x0019_000A])
        entry(Sony.colourTemperature, type: 4, settable: true, enabled: s.whiteBalanceMode == 0x8012 ? 1 : 0,
              value: s.kelvin, range: [UInt16(2500), 9900, 100])
        entry(Sony.recordingState, type: 2, settable: false, enabled: 1, value: s.recording)
        entry(Sony.focusMode, type: 4, settable: true, enabled: 1, value: s.focusMode,
              choices: [UInt16(0x0001), 0x0002, 0x8004])
        // As the A7C II sends them: a position that is valid but read only, and a steps-enabled flag
        // that is 0 and not valid even in manual focus.
        entry(Sony.focusPosition, type: 2, settable: false, enabled: 2, value: s.focusPosition, range: [UInt8(0), 100, 1])
        entry(Sony.focusAdjustEnabled, type: 2, settable: false, enabled: 0, value: UInt8(0))
        // The absolute position in this fake's own units: ten per position step.
        entry(Sony.focusAbsoluteSet, type: 4, settable: true, enabled: 1, value: UInt16(s.focusPosition) * 10,
              range: [UInt16(0), 1000, 1])
        entry(Sony.focusAbsolute, type: 4, settable: false, enabled: 2, value: UInt16(s.focusPosition) * 10)
        entry(Sony.iso, type: 6, settable: true, enabled: 1, value: s.iso,
              choices: [UInt32(0x00FF_FFFF), 100, 200, 400, 800, 1600, 3200])

        var list = Data()
        list.appendLE(count)
        return list + out
    }

    /// A live view object: picture offset and size, focus frame offset and size, padding, the JPEG.
    private func liveView() -> Data {
        var out = Data()
        out.appendLE(UInt32(24))
        out.appendLE(UInt32(Self.jpeg.count))
        out.appendLE(UInt32(16))
        out.appendLE(UInt32(0))
        out.append(Data(count: 8))
        return out + Self.jpeg
    }
}
