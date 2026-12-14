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

    /// Writes the axes that have been measured; guesses are not saved.
    static func save(_ calibration: [Axis: AxisCalibration]) throws {
        guard let file else { return }
        let measured = calibration.filter { !$0.value.isProvisional }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let named = Dictionary(uniqueKeysWithValues: measured.map { ($0.key.rawValue, $0.value) })
        try encoder.encode(named).write(to: file, options: .atomic)
    }
}
