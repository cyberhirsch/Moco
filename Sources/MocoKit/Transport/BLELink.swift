#if canImport(CoreBluetooth)
import CoreBluetooth
import Foundation

/// Bluetooth LE link to a slider or a PONS.
///
/// Written from docs/PROTOCOL.md and in use on an AXIS slider (fw 1.4.4) and a PONS (fw 1.6.3). The device is
/// found by its advertised name, and the service and characteristic ids are the ones the
/// vendor app uses.
@MainActor
public final class BLELink: NSObject, Link {
    public let kind: DeviceKind
    public var onData: ((Bytes) -> Void)?
    /// Called when an open link drops. GAP(link-loss): an axis may keep moving when this happens.
    public var onDisconnect: (() -> Void)?
    public var connectTimeout: Duration = .seconds(15)
    public private(set) var peripheralName: String?

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var writeCharacteristic: CBCharacteristic?
    private var notifyCharacteristic: CBCharacteristic?
    private var writeType: CBCharacteristicWriteType = .withoutResponse
    private var opening: CheckedContinuation<Void, Error>?
    private var isOpen = false

    public init(kind: DeviceKind) {
        self.kind = kind
        super.init()
    }

    private var writeID: CBUUID { CBUUID(string: kind == .slider ? Zeapon.sliderWrite : Zeapon.ponsCharacteristic) }
    private var notifyID: CBUUID { CBUUID(string: kind == .slider ? Zeapon.sliderNotify : Zeapon.ponsCharacteristic) }

    public func open() async throws {
        guard !isOpen else { return }
        let manager = central ?? CBCentralManager(delegate: self, queue: .main)
        central = manager
        let timer = Task { @MainActor [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: self.connectTimeout)
            guard !Task.isCancelled else { return }
            self.finishOpening(LinkError("no \(self.kind.rawValue) found. Is it switched on, and not connected to the Zeapon app?"))
        }
        defer { timer.cancel() }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            opening = continuation
            if manager.state == .poweredOn { startScan() }
        }
    }

    public func write(_ data: Bytes) async throws {
        guard isOpen, let peripheral, let writeCharacteristic else { throw LinkError("\(kind.rawValue) is not connected") }
        peripheral.writeValue(Data(data), for: writeCharacteristic, type: writeType)
    }

    public func close() async {
        isOpen = false
        central?.stopScan()
        if let peripheral { central?.cancelPeripheralConnection(peripheral) }
        peripheral = nil
        writeCharacteristic = nil
        notifyCharacteristic = nil
        finishOpening(LinkError("closed"))
    }

    private func startScan() {
        // The advertisement may not list the service, so scan for everything and match by name.
        central?.scanForPeripherals(withServices: nil)
    }

    private func finishOpening(_ error: Error?) {
        guard let continuation = opening else { return }
        opening = nil
        if let error {
            central?.stopScan()
            continuation.resume(throwing: error)
        } else {
            isOpen = true
            continuation.resume()
        }
    }

    // MARK: events, all delivered on the main queue

    fileprivate func stateChanged(_ state: CBManagerState) {
        switch state {
        case .poweredOn:
            if opening != nil { startScan() }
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

    fileprivate func discovered(_ found: CBPeripheral, name: String?) {
        guard peripheral == nil, opening != nil, Zeapon.kind(fromName: name) == kind else { return }
        peripheral = found
        peripheralName = name
        found.delegate = self
        central?.stopScan()
        central?.connect(found)
    }

    fileprivate func connected(_ found: CBPeripheral) {
        found.discoverServices(nil)
    }

    fileprivate func servicesFound(_ found: CBPeripheral) {
        for service in found.services ?? [] {
            found.discoverCharacteristics(nil, for: service)
        }
    }

    fileprivate func characteristicsFound(_ found: CBPeripheral, service: CBService) {
        for characteristic in service.characteristics ?? [] {
            if characteristic.uuid == writeID { writeCharacteristic = characteristic }
            if characteristic.uuid == notifyID { notifyCharacteristic = characteristic }
        }
        guard let writeCharacteristic, let notifyCharacteristic, !notifyCharacteristic.isNotifying else { return }
        // The vendor app always writes without response; fall back if the device does not offer it.
        writeType = writeCharacteristic.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
        found.setNotifyValue(true, for: notifyCharacteristic)
    }

    fileprivate func notifying(_ characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == notifyID else { return }
        if let error {
            finishOpening(LinkError("could not switch on notifications: \(error.localizedDescription)"))
        } else {
            finishOpening(nil)
        }
    }

    fileprivate func received(_ characteristic: CBCharacteristic) {
        guard characteristic.uuid == notifyID, let value = characteristic.value else { return }
        onData?(Bytes(value))
    }

    fileprivate func dropped(_ error: Error?) {
        let wasOpen = isOpen
        isOpen = false
        peripheral = nil
        writeCharacteristic = nil
        notifyCharacteristic = nil
        finishOpening(LinkError("connection failed: \(error?.localizedDescription ?? "no reason given")"))
        if wasOpen { onDisconnect?() }
    }
}

// CoreBluetooth calls these on the queue given to the manager, which is the main queue.
extension BLELink: CBCentralManagerDelegate, CBPeripheralDelegate {
    public nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let state = central.state
        MainActor.assumeIsolated { stateChanged(state) }
    }

    public nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                           advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name
        MainActor.assumeIsolated { discovered(peripheral, name: name) }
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
        MainActor.assumeIsolated { servicesFound(peripheral) }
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
}
#endif
