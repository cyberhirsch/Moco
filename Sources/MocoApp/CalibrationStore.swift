import Foundation
import MocoKit

/// Keeps the measured calibration of the real rig between launches.
enum CalibrationStore {
    private static var file: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Moco", isDirectory: true)
            .appendingPathComponent("calibration.json")
    }

    /// Saved values where there are any, the provisional guesses for the rest.
    static func load() -> [Axis: AxisCalibration] {
        var result = AxisCalibration.provisional
        guard let file, let data = try? Data(contentsOf: file),
              let saved = try? JSONDecoder().decode([String: AxisCalibration].self, from: data) else { return result }
        for (name, calibration) in saved {
            if let axis = Axis(rawValue: name) { result[axis] = calibration }
        }
        return result
    }

    /// Saves the measured calibration of the given axes and keeps what is on file for the others.
    /// Guesses are not saved.
    static func update(_ calibration: [Axis: AxisCalibration]) throws {
        guard let file else { return }
        var named: [String: AxisCalibration] = [:]
        if let data = try? Data(contentsOf: file),
           let saved = try? JSONDecoder().decode([String: AxisCalibration].self, from: data) {
            named = saved
        }
        for (axis, value) in calibration where !value.isProvisional { named[axis.rawValue] = value }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(named).write(to: file, options: .atomic)
    }
}
