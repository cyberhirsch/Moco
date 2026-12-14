import Foundation

/// A Sony camera over Wi-Fi (PTP/IP with Sony's extension).
///
/// Written from public descriptions of the protocol and tested only against a fake camera in
/// `Tests/MocoKitTests`. It has never talked to a real body. GAP(cam-transport).
@MainActor
public final class SonyPTPCamera: Camera {
    /// User name and password from the camera's "Access Authen. Info" screen. Kept in memory only.
    public struct Login: Sendable {
        public var user: String
        public var password: String
        public var sshPort: Int

        public init(user: String, password: String, sshPort: Int = 22) {
            self.user = user
            self.password = password
            self.sshPort = sshPort
        }
    }

    public private(set) var name = "Sony camera"
    public private(set) var isConnected = false
    public private(set) var framesTaken = 0
    /// Over this path focus can only be stepped nearer or farther. GAP(cam-focus).
    public let focusIsAbsolute = false
    public var isRecording: Bool { properties[Sony.recordingState]?.current == 1 }

    /// One line per step of the conversation with the camera, for the app's log.
    public var log: ((String) -> Void)?
    /// Called once when an open connection is lost, with the reason.
    public var onDisconnect: ((String) -> Void)?
    /// How often all properties are read.
    public var pollInterval: Duration = .milliseconds(500)
    /// How long each step of a button press is held.
    public var pressDuration: Duration = .milliseconds(60)
    /// GAP(cam-latency): how long after the exposure the capture-done event is waited for.
    public var captureTimeout: Duration = .seconds(3)

    /// Everything the camera reported at the last poll, by property code.
    public private(set) var properties: [UInt16: Sony.Property] = [:]
    public private(set) var deviceInfo: Sony.DeviceInfo?

    private let host: String
    private let port: UInt16
    private let login: Login?
    private let clientID: Data
    private var client: PTPIPClient?
    private var poll: Task<Void, Never>?
    private var captureEvents = 0
    private var seenEvents: Set<UInt16> = []
    private var allPropertiesParams: [UInt32] = []
    private var lastLayout = ""
    private var liveViewPrepared = false
    private var lastFocusState = ""
    private var focusProbe: Task<Void, Never>?
    private var liveViewComplaint: UInt16 = 0
    #if os(macOS)
    private var tunnel: SSHTunnel?
    #endif

    /// `clientID` is 16 bytes that identify this computer to the camera; keep it the same between runs.
    /// With a `login` the connection goes through an SSH tunnel, without one straight to `port`.
    public init(host: String, port: UInt16 = 15740, login: Login? = nil, clientID: Data) {
        self.host = host
        self.port = port
        self.login = login
        self.clientID = clientID
    }

    // MARK: connection

    public func connect() async throws {
        guard !isConnected else { return }
        var target = (host: host, port: port)
        if let login {
            #if os(macOS)
            let log = self.log
            let tunnel = try await SSHTunnel.open(host: host, user: login.user, password: login.password,
                                                  sshPort: login.sshPort, remotePort: Int(port)) { line in
                Task { @MainActor in log?(line) }
            }
            self.tunnel = tunnel
            target = ("127.0.0.1", UInt16(tunnel.localPort))
            try? await Task.sleep(for: .milliseconds(200))
            #else
            throw LinkError("connecting with a user name and password needs macOS")
            #endif
        }

        let client = PTPIPClient(host: target.host, port: target.port)
        await client.onEvent { [weak self] event in
            Task { @MainActor in self?.handle(event) }
        }
        do {
            say("connecting to \(target.host):\(target.port)" + (login == nil ? "" : " (tunnel to \(host))"))
            try await client.connect(guid: clientID)
            let reported = await client.cameraName
            if !reported.isEmpty { name = reported }
            say("PTP/IP connected, camera calls itself \"\(reported)\"")
            self.client = client
            try await handshake()
            lastLayout = ""
            try await refresh()
            describeProperties()
            isConnected = true
            startPolling()
        } catch {
            #if os(macOS)
            if let text = tunnel?.errorText, !text.isEmpty {
                for line in text.split(whereSeparator: \.isNewline) { say("ssh: \(line)") }
            }
            #endif
            say("connect failed: \(error)")
            await cleanUp()
            throw error
        }
    }

    public func disconnect() async {
        guard client != nil || isConnected else { return }
        say("disconnecting")
        if let client, isConnected { _ = try? await client.run(Sony.closeSession, timeout: .seconds(1)) }
        await cleanUp()
    }

    private func cleanUp() async {
        isConnected = false
        poll?.cancel()
        poll = nil
        await client?.close()
        client = nil
        properties = [:]
        liveViewPrepared = false
        focusProbe?.cancel()
        focusProbe = nil
        lastFocusState = ""
        #if os(macOS)
        tunnel?.close()
        tunnel = nil
        #endif
    }

    private func dropped(_ error: Error) async {
        guard isConnected else { return }
        say("connection lost: \(error)")
        await cleanUp()
        onDisconnect?(String(describing: error))
    }

    /// OpenSession, then Sony's three-step handshake with the property list request in the middle.
    private func handshake() async throws {
        let session = try await op(Sony.openSession, [1])
        guard session.isOK || session.code == PTPResult.sessionAlreadyOpen else {
            throw refusal("opening a session", session)
        }
        for step: UInt32 in [1, 2] {
            let answer = try await op(Sony.connect, [step, 0, 0])
            guard answer.isOK else { throw refusal("handshake step \(step)", answer) }
        }
        var info: Sony.DeviceInfo?
        // The camera may answer "busy" a few times here. Version 3.00 first, then the older 2.00.
        attempts: for version in [Sony.version300, Sony.version200] {
            for _ in 0..<(version == Sony.version300 ? 10 : 3) {
                let answer = try await op(Sony.getExtDeviceInfo, [UInt32(version), 1])
                if answer.isOK, let parsed = Sony.parseDeviceInfo(answer.data) {
                    info = parsed
                    break attempts
                }
                try await Task.sleep(for: .milliseconds(100))
            }
        }
        guard let info else { throw LinkError("the camera did not send its list of settings (GetExtDeviceInfo)") }
        deviceInfo = info
        say("camera speaks Sony protocol version \(info.version): \(info.properties.count) properties, \(info.controls.count) controls")
        say("controls: " + info.controls.map { String(format: "%04X", $0) }.joined(separator: " "))
        let last = try await op(Sony.connect, [3, 0, 0])
        guard last.isOK else { throw refusal("handshake step 3", last) }
        allPropertiesParams = info.version >= Sony.version300 ? [0, 1] : []
    }

    private func startPolling() {
        poll = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.isConnected else { return }
                try? await Task.sleep(for: self.pollInterval)
                guard !Task.isCancelled, self.isConnected else { return }
                do { try await self.refresh() } catch {
                    if !Task.isCancelled { await self.dropped(error) }
                    return
                }
            }
        }
    }

    /// Reads all properties once.
    public func refresh() async throws {
        guard let client else { throw LinkError("camera is not connected") }
        var answer = try await client.run(Sony.getAllProperties, allPropertiesParams)
        if !answer.isOK, !allPropertiesParams.isEmpty {
            say(String(format: "reading all properties with parameters answered 0x%04X, trying without", answer.code))
            allPropertiesParams = []
            answer = try await client.run(Sony.getAllProperties, [])
        }
        if answer.code == PTPResult.deviceBusy || answer.code == PTPResult.accessDenied { return }
        guard answer.isOK else { throw refusal("reading the settings", answer) }
        let list = Sony.parseProperties(answer.data, twoLists: (deviceInfo?.version ?? Sony.version300) >= Sony.version300)
        if !list.properties.isEmpty { properties = list.properties }
        let layout = "\(list.layout), \(list.parsed) of \(list.declared)"
        if layout != lastLayout {
            lastLayout = layout
            say("all properties: \(answer.data.count) bytes, read \(list.parsed) of \(list.declared) entries (\(list.layout))")
            if !list.isComplete {
                say("the list did not read cleanly; first bytes: " + answer.data.prefix(480).hex)
            }
        }
    }

    /// Writes the settings this app uses, and every code the camera sent, into the log once.
    private func describeProperties() {
        let wanted = [Sony.exposureMode, Sony.shutter, Sony.aperture, Sony.iso, Sony.whiteBalanceMode,
                      Sony.colourTemperature, Sony.focusMode, Sony.recordingState, Sony.liveViewStatus,
                      Sony.saveDestination, Sony.batteryPercent, Sony.focusPosition, Sony.focusAdjustEnabled]
        for code in wanted {
            guard let p = properties[code] else {
                say("\(Sony.name(code)) (\(String(format: "%04X", code))): not reported")
                continue
            }
            var line = String(format: "%@ (%04X): type %d, settable %d, enabled %d, value 0x%X",
                              Sony.name(code), code, p.type, p.getSet, p.enabled, p.current)
            if !p.choices.isEmpty {
                line += ", \(p.choices.count) choices: " + p.choices.prefix(80).map { String(format: "%X", $0) }.joined(separator: " ")
            }
            if !p.range.isEmpty { line += ", range " + p.range.map { String($0) }.joined(separator: "/") }
            say(line)
        }
        say("all codes: " + properties.keys.sorted().map { String(format: "%04X", $0) }.joined(separator: " "))
    }

    private func handle(_ event: PTPEvent) {
        if event.code == Sony.eventCaptured { captureEvents += 1 }
        if event.code == Sony.eventPropertyChanged {
            Task { try? await self.refresh() }
        } else if seenEvents.insert(event.code).inserted || event.code == Sony.eventCaptured {
            say(String(format: "event 0x%04X ", event.code) + event.params.map { String(format: "%X", $0) }.joined(separator: " "))
        }
    }

    // MARK: settings

    private static func code(_ setting: CameraSetting) -> UInt16? {
        switch setting {
        case .shutter: return Sony.shutter
        case .aperture: return Sony.aperture
        case .iso: return Sony.iso
        case .whiteBalance: return Sony.colourTemperature
        case .focus: return nil
        }
    }

    /// A raw property value in the app's units, nil for values with no number (auto, bulb, no lens).
    private static func decode(_ setting: CameraSetting, _ raw: UInt64) -> Double? {
        switch setting {
        case .shutter: return Sony.shutterSeconds(raw)
        case .aperture: return Sony.apertureValue(raw)
        case .iso: return Sony.isoValue(raw)
        case .whiteBalance: return raw > 0 && raw < 0xFFFF ? Double(raw) : nil
        case .focus: return nil
        }
    }

    public static let focusReason = "Over Wi-Fi this camera's focus can only be stepped nearer or farther, "
        + "so it cannot follow keyframes. Use the step buttons in the Sony camera section."

    public func capability(_ setting: CameraSetting) -> SettingCapability {
        guard let code = Self.code(setting) else {
            return SettingCapability(range: 0...1, unavailableReason: Self.focusReason)
        }
        let title = setting.title.lowercased()
        guard let property = properties[code] else {
            return SettingCapability(values: setting.standardValues, range: setting.standardRange,
                                     unavailableReason: isConnected ? "The camera does not report its \(title)."
                                                                    : "The camera is not connected.")
        }
        if setting == .whiteBalance {
            var range = setting.standardRange
            if property.range.count == 3, property.range[0] >= 1000, property.range[0] < property.range[1] {
                range = Double(property.range[0])...Double(property.range[1])
            }
            let mode = properties[Sony.whiteBalanceMode]
            let inKelvinMode = mode?.current == Sony.whiteBalanceKelvinMode
            let canSwitch = mode?.isWritable == true
                && (mode?.choices.isEmpty == true || mode?.choices.contains(Sony.whiteBalanceKelvinMode) == true)
            let usable = (inKelvinMode && property.isWritable) || canSwitch
            return SettingCapability(range: range, unavailableReason: usable ? nil
                                     : "The camera does not allow setting the colour temperature right now.")
        }
        var values = Set(property.choices.compactMap { Self.decode(setting, $0) }.filter { $0 > 0 }).sorted()
        if values.isEmpty { values = setting.standardValues ?? [] }
        let range = (values.first ?? setting.standardRange.lowerBound)...(values.last ?? setting.standardRange.upperBound)
        return SettingCapability(values: values, range: range, unavailableReason: property.isWritable ? nil
                                 : "The camera does not allow changing the \(title) in its current mode.")
    }

    /// 0 means the camera has no number for it (auto ISO, bulb, no lens).
    public func value(_ setting: CameraSetting) -> Double {
        guard let code = Self.code(setting) else { return 0.5 }
        return properties[code].flatMap { Self.decode(setting, $0.current) } ?? 0
    }

    public func set(_ setting: CameraSetting, to value: Double) async throws {
        guard isConnected else { throw LinkError("camera is not connected") }
        guard let code = Self.code(setting) else { throw LinkError(Self.focusReason) }
        if setting == .whiteBalance {
            try await setKelvin(value)
            return
        }
        guard let property = properties[code] else {
            throw LinkError("the camera does not report its \(setting.title.lowercased())")
        }
        guard value > 0, value.isFinite else { throw LinkError("\(value) is not a usable \(setting.title.lowercased())") }
        // Prefer one of the values the camera offers; pack the number ourselves only when it offers none.
        let offered = property.choices.compactMap { raw in Self.decode(setting, raw).map { (raw, $0) } }.filter { $0.1 > 0 }
        let raw: UInt64
        if let nearest = offered.min(by: { abs(Foundation.log($0.1 / value)) < abs(Foundation.log($1.1 / value)) }) {
            raw = nearest.0
        } else {
            switch setting {
            case .shutter: raw = Sony.shutterRaw(value)
            case .aperture: raw = Sony.apertureRaw(value)
            default: raw = UInt64(max(value.rounded(), 0))
            }
        }
        try await write(code, raw)
    }

    /// Switches white balance to colour temperature if needed, then sets the Kelvin value.
    private func setKelvin(_ kelvin: Double) async throws {
        if properties[Sony.whiteBalanceMode]?.current != Sony.whiteBalanceKelvinMode {
            try await write(Sony.whiteBalanceMode, Sony.whiteBalanceKelvinMode)
            for _ in 0..<8 {                                 // the Kelvin value becomes settable a moment later
                try await refresh()
                if properties[Sony.colourTemperature]?.isWritable == true { break }
                try await Task.sleep(for: .milliseconds(200))
            }
        }
        let range = properties[Sony.colourTemperature]?.range ?? []
        let step = range.count == 3 && range[2] > 0 ? Double(range[2]) : 100
        var wanted = (kelvin / step).rounded() * step
        if range.count == 3, range[0] < range[1] { wanted = min(max(wanted, Double(range[0])), Double(range[1])) }
        try await write(Sony.colourTemperature, UInt64(max(wanted, 0)))
    }

    /// Sets one property and remembers the value until the next poll confirms it.
    private func write(_ code: UInt16, _ raw: UInt64) async throws {
        guard let property = properties[code] else { throw LinkError("the camera does not report its \(Sony.name(code))") }
        guard property.isWritable else {
            throw LinkError("the camera does not allow changing the \(Sony.name(code)) right now "
                            + "(settable \(property.getSet), enabled \(property.enabled))")
        }
        if property.current == raw { return }                 // a dragged slider asks for the same value many times
        guard let data = Sony.encode(raw, type: property.type) else {
            throw LinkError("the \(Sony.name(code)) has a type this app cannot write (\(property.type))")
        }
        let answer = try await op(Sony.setValue, [UInt32(code)], send: data)
        guard answer.isOK else { throw refusal("setting the \(Sony.name(code))", answer) }
        properties[code]?.current = raw
    }

    // MARK: buttons

    private func press(_ code: UInt16, down: Bool) async throws {
        var data = Data()
        data.appendLE(UInt16(down ? Sony.buttonDown : Sony.buttonUp))
        let answer = try await op(Sony.control, [UInt32(code)], send: data)
        guard answer.isOK else { throw refusal("\(Sony.name(code)) \(down ? "down" : "up")", answer) }
    }

    /// Half press, full press, release; then waits for the camera to report the capture.
    public func trigger() async throws {
        guard isConnected else { throw LinkError("camera is not connected") }
        let before = captureEvents
        let started = Date()
        try await press(Sony.halfPress, down: true)
        try await Task.sleep(for: pressDuration)
        try await press(Sony.release, down: true)
        try await Task.sleep(for: pressDuration)
        try await press(Sony.release, down: false)
        try await press(Sony.halfPress, down: false)

        let exposure = min(max(value(.shutter), 0), 60)
        let limit = started.addingTimeInterval(exposure + Double(captureTimeout.components.seconds)
                                               + Double(captureTimeout.components.attoseconds) / 1e18)
        while captureEvents == before, Date() < limit {
            try await Task.sleep(for: .milliseconds(15))
        }
        let took = Date().timeIntervalSince(started)
        if captureEvents == before {
            // GAP(cam-latency): which event means "done" on this body is not confirmed, so this is not an error.
            say(String(format: "trigger: no capture event (0xC206) within %.1f s, carrying on", took))
        } else {
            say(String(format: "trigger: capture reported after %.0f ms", took * 1000))
        }
        framesTaken += 1
    }

    /// Presses the movie button if the recording state is not already the wanted one.
    public func setRecording(_ on: Bool) async throws {
        guard isConnected else { throw LinkError("camera is not connected") }
        try await refresh()
        guard isRecording != on else { return }
        try await press(Sony.movieButton, down: true)
        try await Task.sleep(for: pressDuration)
        try await refresh()
        say("record: after button down the camera reports \(isRecording ? "recording" : "not recording")")
        try await press(Sony.movieButton, down: false)
        for _ in 0..<12 {
            try await refresh()
            if isRecording == on { break }
            try await Task.sleep(for: .milliseconds(200))
        }
        say("record: after button up the camera reports \(isRecording ? "recording" : "not recording")")
        guard isRecording == on else {
            throw LinkError("the camera did not \(on ? "start" : "stop") recording. Is it in movie mode with a card in it?")
        }
    }

    /// Moves focus by a step: negative nearer, positive farther, size 1 (small) to 7 (large).
    /// Needs the lens in manual focus. Unconfirmed on the A7C II. GAP(cam-focus).
    public func focusStep(_ notches: Int) async throws {
        guard isConnected else { throw LinkError("camera is not connected") }
        let step = min(max(notches, -7), 7)
        guard step != 0 else { return }
        let mode = properties[Sony.focusMode]?.current
        let enabled = properties[Sony.focusAdjustEnabled]?.current
        let listed = deviceInfo?.controls.contains(Sony.focusAdjust)
        let state = "focus mode \(mode.map { String(format: "0x%X", $0) } ?? "not reported"), "
            + "steps enabled \(enabled.map { String($0) } ?? "not reported"), "
            + "control \(listed == true ? "listed" : "not listed") by the camera"
        if state != lastFocusState {
            lastFocusState = state
            say("focus step: " + state)
        }
        // The camera takes focus steps only in manual focus; it says so itself where it reports the flag.
        if enabled == 0 || (enabled == nil && mode != nil && mode != Sony.focusModeManual) {
            throw LinkError("the camera only takes focus steps in manual focus. Set Focus Mode to MF on the camera or the lens.")
        }
        let position = properties[Sony.focusPosition]?.current
        let answer = try await op(Sony.control, [UInt32(Sony.focusAdjust)], send: Sony.encodeSigned16(step))
        guard answer.isOK else { throw refusal("the focus step", answer) }
        if let position, focusProbe == nil {
            // Once per connection: does the camera's own focus position follow a step?
            focusProbe = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(700))
                guard let self, self.isConnected else { return }
                try? await self.refresh()
                let now = self.properties[Sony.focusPosition]?.current
                self.say("focus step: camera's focus position was \(position), is \(now.map { String($0) } ?? "not reported") after a step of \(step)")
            }
        }
    }

    // MARK: live view

    /// One live view picture as JPEG data, nil when the camera has none ready.
    public func liveViewFrame() async throws -> Data? {
        guard isConnected, let client else { throw LinkError("camera is not connected") }
        if !liveViewPrepared {
            liveViewPrepared = true
            let info = try await op(Sony.getObjectInfo, [Sony.liveViewHandle])
            say("live view: object info \(info.data.count) bytes")
        }
        let answer: PTPResult
        do {
            answer = try await client.run(Sony.getObject, [Sony.liveViewHandle], timeout: .seconds(4))
        } catch {
            await dropped(error)
            throw error
        }
        guard answer.isOK else {
            if answer.code != liveViewComplaint {
                liveViewComplaint = answer.code
                say(String(format: "live view: the camera answered 0x%04X", answer.code))
            }
            return nil
        }
        guard let picture = Sony.liveViewJPEG(answer.data) else {
            if liveViewComplaint != 1 {
                liveViewComplaint = 1
                say("live view: no JPEG in \(answer.data.count) bytes; first bytes: " + answer.data.prefix(64).hex)
            }
            return nil
        }
        if liveViewComplaint != 0xFFFF {
            liveViewComplaint = 0xFFFF
            say("live view: first picture, \(picture.count) bytes (object \(answer.data.count) bytes, header "
                + answer.data.prefix(16).hex + ")")
        }
        return picture
    }

    // MARK: plumbing

    /// Runs one operation and writes it into the log.
    private func op(_ code: UInt16, _ params: [UInt32] = [], send: Data? = nil) async throws -> PTPResult {
        guard let client else { throw LinkError("camera is not connected") }
        let text = String(format: "%04X", code) + " [" + params.map { String(format: "%X", $0) }.joined(separator: ",") + "]"
            + (send.map { " data " + $0.hex } ?? "")
        do {
            let answer = try await client.run(code, params, send: send)
            say(text + String(format: " -> %04X", answer.code)
                + (answer.params.isEmpty ? "" : " [" + answer.params.map { String(format: "%X", $0) }.joined(separator: ",") + "]")
                + (answer.data.isEmpty ? "" : ", \(answer.data.count) bytes"))
            return answer
        } catch {
            say(text + " failed: \(error)")
            if isConnected { await dropped(error) }
            throw error
        }
    }

    private func refusal(_ what: String, _ answer: PTPResult) -> LinkError {
        LinkError(String(format: "the camera refused %@ (answer 0x%04X)", what, answer.code))
    }

    private func say(_ line: String) {
        log?(line)
    }
}
