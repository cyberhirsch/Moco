import Foundation
import MocoKit

/// One device the user can add under Devices.
enum DeviceChoice: String, Codable, CaseIterable, Identifiable {
    case axisSlider, ponsHead, simSlider, simHead

    var id: String { rawValue }

    var title: String {
        switch self {
        case .axisSlider: return "AXIS slider"
        case .ponsHead: return "PONS head"
        case .simSlider: return "Simulated slider"
        case .simHead: return "Simulated head"
        }
    }

    /// What it says in the Add device menu.
    var menuTitle: String {
        switch self {
        case .axisSlider: return "Zeapon AXIS slider (Bluetooth)"
        case .ponsHead: return "Zeapon PONS head (Bluetooth)"
        case .simSlider: return "Simulated slider"
        case .simHead: return "Simulated head"
        }
    }

    var kind: DeviceKind { self == .axisSlider || self == .simSlider ? .slider : .pons }
    var isSimulated: Bool { self == .simSlider || self == .simHead }
}

/// A named set of devices, chosen from the menu at the top of the window.
struct RigPreset: Codable, Identifiable, Hashable {
    var name: String
    var devices: [DeviceChoice]
    var id: String { name }

    static let zeapon = RigPreset(name: "Zeapon over Bluetooth", devices: [.axisSlider, .ponsHead])
    static let builtIn = [zeapon]
}

/// The device list as it was when the app was last used, so the next start brings it back.
enum LastDevices {
    private static let key = "rig.devices"

    static func load() -> [DeviceChoice] {
        (UserDefaults.standard.stringArray(forKey: key) ?? []).compactMap(DeviceChoice.init(rawValue:))
    }

    static func save(_ devices: [DeviceChoice]) {
        UserDefaults.standard.set(devices.map(\.rawValue), forKey: key)
    }
}

/// The user's own presets, kept between launches.
enum PresetStore {
    private static var file: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Moco", isDirectory: true)
            .appendingPathComponent("presets.json")
    }

    static func load() -> [RigPreset] {
        guard let file, let data = try? Data(contentsOf: file),
              let presets = try? JSONDecoder().decode([RigPreset].self, from: data) else { return [] }
        return presets
    }

    static func save(_ presets: [RigPreset]) throws {
        guard let file else { return }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(presets).write(to: file, options: .atomic)
    }
}
