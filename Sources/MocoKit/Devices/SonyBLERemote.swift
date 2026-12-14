#if canImport(CoreBluetooth)
import CoreBluetooth
import Foundation

/// Sony's Bluetooth remote over CoreBluetooth: finds the camera, subscribes to its state and
/// presses its buttons. Written from `SonyRemote` and never run against a camera. GAP(cam-transport).
///
/// Pairing is done by macOS: the first protected read or write makes the system ask, while the
/// camera shows its pairing screen.
@MainActor
public final class SonyBLERemote: NSObject, CameraRemote {
    public private(set) var isConnected = false
    public private(set) var cameraName: String?
    /// States as last notified by the camera; nil until it has said something.
    public private(set) var focusAcquired: Bool?
    public private(set) var shutterActive: Bool?
    public private(set) var isRecording: Bool?

    public var log: ((String) -> Void)?
    public var onChange: (() -> Void)?
    /// Called when an open connection drops.
    public var onDisconnect: ((String) -> Void)?
    public var connectTimeout: Duration = .seconds(25)
    /// How long a full press is held, and how long the exposure report is waited for.
    public var pressDuration: Duration = .milliseconds(120)
    public var shutterTimeout: Duration = .seconds(4)

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var commandCharacteristic: CBCharacteristic?
    private var statusCharacteristic: CBCharacteristic?
    private var opening: CheckedContinuation<Void, Error>?
    private var writing: CheckedContinuation<Void, Error>?
    private var writeBusy = false
    private var writeQueue: [CheckedContinuation<Void, Never>] = []
    private var sawUnready = false
    private var shutterReports = 0

    private let serviceID = CBUUID(string: SonyRemote.service)
    private let commandID = CBUUID(string: SonyRemote.command)
    private let statusID = CBUUID(string: SonyRemote.status)

    // MARK: connection

    public func connect() async throws {
        guard !isConnected else { return }
        let manager = central ?? CBCentralManager(delegate: self, queue: .main)
        central = manager
        sawUnready = false
        let timer = Task { @MainActor [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: self.connectTimeout)
            guard !Task.isCancelled else { return }
            self.finishOpening(LinkError(self.peripheral == nil
                ? (self.sawUnready
                   ? "a Sony camera was found, but its Bluetooth remote control is off or it is not in pairing mode. "
                     + "Switch on Bluetooth Rmt Ctrl, and for the first connection open the camera's Bluetooth pairing screen."
                   : "no Sony camera found over Bluetooth. Is Bluetooth on in the camera, and the pairing screen open for the first connection?")
                : "the camera was found but did not finish connecting. If macOS asked to pair, accept it and try again."))
        }
        defer { timer.cancel() }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            opening = continuation
            if manager.state == .poweredOn { search() }
        }
    }

    public func disconnect() async {
        let wasConnected = isConnected
        reset()
        finishOpening(LinkError("closed"))
        if wasConnected { say("disconnected") }
    }

    private func reset() {
        isConnected = false
        central?.stopScan()
        if let peripheral { central?.cancelPeripheralConnection(peripheral) }
        peripheral = nil
        commandCharacteristic = nil
        statusCharacteristic = nil
        focusAcquired = nil
        shutterActive = nil
        isRecording = nil
        if let writing {
            self.writing = nil
            writing.resume(throwing: LinkError("the Bluetooth connection to the camera closed"))
        }
    }

    private func search() {
        guard let central, peripheral == nil else { return }
        // A camera that macOS already holds a connection to does not advertise.
        if let known = central.retrieveConnectedPeripherals(withServices: [serviceID]).first {
            say("using the camera macOS is already connected to: \(known.name ?? "unnamed")")
            adopt(known)
            return
        }
        say("scanning for a Sony camera")
        central.scanForPeripherals(withServices: nil)
    }

    private func adopt(_ found: CBPeripheral) {
        peripheral = found
        cameraName = found.name
        found.delegate = self
        central?.stopScan()
        central?.connect(found)
    }

    private func finishOpening(_ error: Error?) {
        guard let continuation = opening else { return }
        opening = nil
        if let error {
            reset()
            continuation.resume(throwing: error)
        } else {
            isConnected = true
            continuation.resume()
        }
    }

    // MARK: buttons

    public func press(_ button: SonyRemote.Button, down: Bool) async throws {
        try await write(SonyRemote.frame(button, down: down))
    }

    /// Holds or releases a zoom or focus rocker; `speed` 0...1.
    public func hold(_ rocker: SonyRemote.Rocker, down: Bool, speed: Double = 0.5) async throws {
        try await write(SonyRemote.frame(rocker, down: down, speed: speed))
    }

    /// One short push of a rocker.
    public func nudge(_ rocker: SonyRemote.Rocker, speed: Double = 0.3, for duration: Duration = .milliseconds(150)) async throws {
        try await hold(rocker, down: true, speed: speed)
        try? await Task.sleep(for: duration)
        try await hold(rocker, down: false)
    }

    public func shutter() async throws {
        let before = shutterReports
        try await press(.halfPress, down: true)
        try await press(.fullPress, down: true)
        try await Task.sleep(for: pressDuration)
        try await press(.fullPress, down: false)
        try await press(.halfPress, down: false)
        let clock = ContinuousClock()
        let limit = clock.now + shutterTimeout
        while shutterReports == before, clock.now < limit {
            try await Task.sleep(for: .milliseconds(15))
        }
        if shutterReports == before { say("shutter: the camera did not report an exposure within \(shutterTimeout)") }
    }

    public func pressRecord() async throws {
        try await press(.record, down: true)
        try await press(.record, down: false)
    }

    /// Writes with response, one at a time, so a refusal (not paired, remote switched off) is seen.
    private func write(_ bytes: Bytes) async throws {
        if writeBusy {
            await withCheckedContinuation { writeQueue.append($0) }
        } else {
            writeBusy = true
        }
        defer {
            if writeQueue.isEmpty { writeBusy = false } else { writeQueue.removeFirst().resume() }
        }
        guard isConnected, let peripheral, let commandCharacteristic else {
            throw LinkError("the Bluetooth remote is not connected")
        }
        say("-> " + Data(bytes).hex)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            writing = continuation
            peripheral.writeValue(Data(bytes), for: commandCharacteristic, type: .withResponse)
        }
    }

    private func explain(_ error: Error) -> LinkError {
        let code = (error as NSError).code
        if (error as NSError).domain == CBATTErrorDomain {
            switch code {
            case CBATTError.insufficientAuthentication.rawValue, CBATTError.insufficientEncryption.rawValue,
                 CBATTError.insufficientAuthorization.rawValue:
                return LinkError("the camera wants to be paired first. Open its Bluetooth pairing screen, connect again and accept the request macOS shows.")
            case 0x80...0x9F:
                return LinkError("the camera refused the command (error \(code)). Bluetooth Rmt Ctrl is probably switched off in the camera.")
            default:
                break
            }
        }
        return LinkError("Bluetooth error: \(error.localizedDescription)")
    }

    private func say(_ line: String) {
        log?("remote " + line)
    }

    // MARK: events, all delivered on the main queue

    fileprivate func stateChanged(_ state: CBManagerState) {
        switch state {
        case .poweredOn:
            if opening != nil { search() }
        case .unauthorized:
            finishOpening(LinkError("Bluetooth is not allowed for this app. Allow it in System Settings, Privacy and Security."))
        case .poweredOff:
            finishOpening(LinkError("Bluetooth is switched off"))
        case .unsupported:
            finishOpening(LinkError("this Mac has no Bluetooth LE"))
        default:
            break
        }
    }

    fileprivate func discovered(_ found: CBPeripheral, name: String?, manufacturer: Data?) {
        guard peripheral == nil, opening != nil, let manufacturer,
              let advertisement = SonyRemote.advertisement(manufacturer) else { return }
        say("found \(name ?? "a Sony camera"): pairing \(advertisement.pairingOpen ? "open" : "closed"), "
            + "remote \(advertisement.remoteEnabled ? "on" : "off"), data " + manufacturer.hex)
        // A camera that is neither paired with this Mac nor in pairing mode would refuse; keep looking,
        // but still try one whose remote is on (it may be paired already).
        guard advertisement.remoteEnabled || advertisement.pairingOpen else {
            sawUnready = true
            return
        }
        adopt(found)
        cameraName = name ?? found.name
    }

    fileprivate func connected(_ found: CBPeripheral) {
        say("connected, looking for the remote control service")
        found.discoverServices([serviceID])
    }

    fileprivate func servicesFound(_ found: CBPeripheral, error: Error?) {
        guard let service = found.services?.first(where: { $0.uuid == serviceID }) else {
            finishOpening(LinkError("this camera does not offer the Bluetooth remote control service"
                                    + (error.map { " (\($0.localizedDescription))" } ?? "")))
            return
        }
        found.discoverCharacteristics([commandID, statusID], for: service)
    }

    fileprivate func characteristicsFound(_ found: CBPeripheral, service: CBService) {
        for characteristic in service.characteristics ?? [] {
            if characteristic.uuid == commandID { commandCharacteristic = characteristic }
            if characteristic.uuid == statusID { statusCharacteristic = characteristic }
        }
        guard commandCharacteristic != nil, let statusCharacteristic else {
            finishOpening(LinkError("the camera's remote control service is missing its command or status channel"))
            return
        }
        say("subscribing to the camera's state (macOS may ask to pair now)")
        found.setNotifyValue(true, for: statusCharacteristic)
    }

    fileprivate func notifying(_ characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == statusID else { return }
        if let error {
            say("subscribing failed: \(error.localizedDescription)")
            finishOpening(explain(error))
        } else {
            say("ready")
            finishOpening(nil)
        }
    }

    fileprivate func received(_ characteristic: CBCharacteristic) {
        guard characteristic.uuid == statusID, let value = characteristic.value else { return }
        say("<- " + value.hex)
        switch SonyRemote.status(Bytes(value)) {
        case .focus(let on): focusAcquired = on
        case .shutter(let on):
            shutterActive = on
            if on { shutterReports += 1 }
        case .recording(let on): isRecording = on
        case nil: break
        }
        onChange?()
    }

    fileprivate func wrote(_ error: Error?) {
        guard let continuation = writing else { return }
        writing = nil
        if let error {
            say("write refused: \(error.localizedDescription)")
            continuation.resume(throwing: explain(error))
        } else {
            continuation.resume()
        }
    }

    fileprivate func dropped(_ error: Error?) {
        let wasConnected = isConnected
        let reason = error?.localizedDescription ?? "no reason given"
        reset()
        finishOpening(LinkError("the Bluetooth connection failed: \(reason)"))
        if wasConnected {
            say("connection lost: \(reason)")
            onDisconnect?(reason)
        }
    }
}

// CoreBluetooth calls these on the queue given to the manager, which is the main queue.
extension SonyBLERemote: CBCentralManagerDelegate, CBPeripheralDelegate {
    public nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let state = central.state
        MainActor.assumeIsolated { stateChanged(state) }
    }

    public nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                           advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name
        let manufacturer = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data
        MainActor.assumeIsolated { discovered(peripheral, name: name, manufacturer: manufacturer) }
    }

    public nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        MainActor.assumeIsolated { connected(peripheral) }
    }

    public nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated { dropped(error) }
    }

    public nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated { dropped(error) }
    }

    public nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        MainActor.assumeIsolated { servicesFound(peripheral, error: error) }
    }

    public nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        MainActor.assumeIsolated { characteristicsFound(peripheral, service: service) }
    }

    public nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated { notifying(characteristic, error: error) }
    }

    public nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated { received(characteristic) }
    }

    public nonisolated func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated { wrote(error) }
    }
}
#endif
