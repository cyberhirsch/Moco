import Foundation

/// Sony's Bluetooth LE remote control: the bytes, without any Bluetooth code.
/// From public descriptions of the protocol; unconfirmed on an A7C II. GAP(cam-transport).
///
/// It presses buttons and reports three states. It cannot set exposure or white balance and
/// carries no picture.
public enum SonyRemote {
    public static let service = "8000FF00-FF00-FFFF-FFFF-FFFFFFFFFFFF"
    /// Commands are written here.
    public static let command = "FF01"
    /// The camera notifies its state here.
    public static let status = "FF02"

    public enum Button: UInt8, Sendable, CaseIterable {
        case halfPress = 0x06
        case fullPress = 0x08
        case record = 0x0E
        case afOn = 0x14
        case c1 = 0x20
    }

    /// Controls that take a speed while held.
    public enum Rocker: UInt8, Sendable, CaseIterable {
        case zoomIn = 0x44
        case zoomOut = 0x46
        case focusNear = 0x6A
        case focusFar = 0x6C

        /// Slowest speed the camera reacts to.
        var minimum: UInt8 { self == .zoomIn || self == .zoomOut ? 0x10 : 0x00 }
    }

    /// The lowest bit of the code says pressed (1) or released (0).
    public static func frame(_ button: Button, down: Bool) -> Bytes {
        [0x01, button.rawValue | (down ? 1 : 0)]
    }

    /// `speed` 0...1; a released rocker always sends speed 0.
    public static func frame(_ rocker: Rocker, down: Bool, speed: Double = 0.5) -> Bytes {
        let low = Double(rocker.minimum)
        let value = UInt8(min(max(low + speed * (127 - low), low), 127).rounded())
        return [0x02, rocker.rawValue | (down ? 1 : 0), down ? value : 0]
    }

    public enum Status: Equatable, Sendable {
        case focus(Bool)
        case shutter(Bool)
        case recording(Bool)
    }

    /// Reads one notification: `02`, what it is about, and a flag byte whose bit 0x20 means "on".
    public static func status(_ bytes: Bytes) -> Status? {
        guard bytes.count >= 3, bytes[0] == 0x02 else { return nil }
        let on = bytes[2] & 0x20 != 0
        switch bytes[1] {
        case 0x3F: return .focus(on)
        case 0xA0: return .shutter(on)
        case 0xD5: return .recording(on)
        default: return nil
        }
    }

    /// What a camera says about itself while it advertises.
    public struct Advertisement: Equatable, Sendable {
        /// The camera is waiting to be paired (its Bluetooth pairing screen is open).
        public var pairingOpen: Bool
        /// "Bluetooth Rmt Ctrl" is switched on in the camera.
        public var remoteEnabled: Bool
    }

    /// Reads the manufacturer data of an advertisement; nil when it is not a Sony camera.
    /// It starts with Sony's company id `2D 01` and the device type `03 00`; the byte after
    /// tag `22` carries the flags.
    public static func advertisement(_ data: Data) -> Advertisement? {
        let bytes = Bytes(data)
        guard bytes.count >= 4, Array(bytes[0..<4]) == [0x2D, 0x01, 0x03, 0x00] else { return nil }
        guard let tag = bytes[4...].firstIndex(of: 0x22), tag + 1 < bytes.count else {
            return Advertisement(pairingOpen: false, remoteEnabled: false)
        }
        let flags = bytes[tag + 1]
        return Advertisement(pairingOpen: flags & 0x40 != 0, remoteEnabled: flags & 0x02 != 0)
    }
}

/// The part of a remote that a shot needs: take a picture, start and stop recording.
@MainActor
public protocol CameraRemote: AnyObject {
    var isConnected: Bool { get }
    /// nil until the camera has reported it.
    var isRecording: Bool? { get }
    /// Presses the shutter fully and returns when the camera reports the exposure, or after a timeout.
    func shutter() async throws
    /// Presses the record button once.
    func pressRecord() async throws
}

/// A camera whose trigger and record button go through a remote (Bluetooth), while the settings
/// come from another connection (Wi-Fi) or are not available at all.
@MainActor
public final class RemoteTriggerCamera: Camera {
    public static let settingsReason = "The Bluetooth remote can only press buttons. It cannot set this; connect over Wi-Fi as well."

    public let remote: CameraRemote
    /// Where shutter, aperture, ISO and white balance go, if there is such a connection.
    public let settings: Camera?
    public private(set) var framesTaken = 0
    private var assumedRecording = false
    /// How long a record press is given to show up in the camera's state.
    public var recordTimeout: Duration = .seconds(3)

    public init(remote: CameraRemote, settings: Camera?) {
        self.remote = remote
        self.settings = settings
    }

    public var name: String { settings?.name ?? "Sony camera (Bluetooth remote)" }
    public var isConnected: Bool { remote.isConnected }
    public var isRecording: Bool { remote.isRecording ?? settings?.isRecording ?? assumedRecording }
    public var focusIsAbsolute: Bool { settings?.focusIsAbsolute ?? false }

    // The connections are opened and closed by whoever made them.
    public func connect() async throws {}
    public func disconnect() async {}

    public func capability(_ setting: CameraSetting) -> SettingCapability {
        if let settings, settings.isConnected { return settings.capability(setting) }
        return SettingCapability(values: setting.standardValues, range: setting.standardRange,
                                 unavailableReason: Self.settingsReason)
    }

    public func value(_ setting: CameraSetting) -> Double {
        settings?.value(setting) ?? 0
    }

    public func set(_ setting: CameraSetting, to value: Double) async throws {
        guard let settings, settings.isConnected else { throw LinkError(Self.settingsReason) }
        try await settings.set(setting, to: value)
    }

    public func trigger() async throws {
        try await remote.shutter()
        framesTaken += 1
    }

    public func setRecording(_ on: Bool) async throws {
        guard isRecording != on else { return }
        try await remote.pressRecord()
        let clock = ContinuousClock()
        let limit = clock.now + recordTimeout
        while remote.isRecording != on, clock.now < limit {
            try await Task.sleep(for: .milliseconds(50))
        }
        if let reported = remote.isRecording, reported != on {
            throw LinkError("the camera did not \(on ? "start" : "stop") recording")
        }
        assumedRecording = on                                // the camera never said; take the press as done
    }
}
