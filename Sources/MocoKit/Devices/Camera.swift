import Foundation

public enum CameraSetting: String, CaseIterable, Codable, Sendable, Identifiable {
    case shutter, aperture, iso, whiteBalance, focus

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .shutter: return "Shutter"
        case .aperture: return "Aperture"
        case .iso: return "ISO"
        case .whiteBalance: return "White balance"
        case .focus: return "Focus"
        }
    }

    /// Stepped settings jump at keyframes; continuous ones follow a curve.
    public var isStepped: Bool {
        self == .shutter || self == .aperture || self == .iso
    }

    /// Shutter is in seconds, aperture an f-number, white balance in Kelvin, focus 0...1 (near to far).
    public func format(_ value: Double) -> String {
        // A value the camera has not reported yet (0, NaN, infinite) has no meaningful text,
        // and converting it to Int would trap.
        guard value.isFinite, self == .focus || value > 0 else { return "–" }
        switch self {
        case .shutter:
            return value >= 0.4 ? String(format: "%g s", (value * 10).rounded() / 10)
                                : "1/\(Int((1 / value).rounded()))"
        case .aperture: return String(format: "f/%g", (value * 10).rounded() / 10)
        case .iso: return String(Int(value.rounded()))
        case .whiteBalance: return "\(Int((value / 100).rounded()) * 100) K"
        case .focus: return String(format: "%.3f", value)
        }
    }

    /// Standard full and third stops; the real list comes from the camera. GAP(cam-properties).
    public var standardValues: [Double]? {
        switch self {
        case .shutter:
            return [8000, 6400, 5000, 4000, 3200, 2500, 2000, 1600, 1250, 1000, 800, 640, 500, 400, 320, 250, 200,
                    160, 125, 100, 80, 60, 50, 40, 30, 25, 20, 15, 13, 10, 8, 6, 5, 4, 3].map { 1 / $0 }
                + [0.4, 0.5, 0.6, 0.8, 1, 1.3, 1.6, 2, 2.5, 3.2, 4, 5, 6, 8, 10, 13, 15, 20, 25, 30]
        case .aperture:
            return [1.4, 1.6, 1.8, 2, 2.2, 2.5, 2.8, 3.2, 3.5, 4, 4.5, 5, 5.6, 6.3, 7.1, 8, 9, 10, 11, 13, 14, 16, 18, 20, 22]
        case .iso:
            return [100, 125, 160, 200, 250, 320, 400, 500, 640, 800, 1000, 1250, 1600, 2000, 2500, 3200, 4000,
                    5000, 6400, 8000, 10000, 12800, 16000, 20000, 25600, 32000, 40000, 51200]
        case .whiteBalance, .focus:
            return nil
        }
    }

    public var standardRange: ClosedRange<Double> {
        switch self {
        case .shutter: return (1.0 / 8000)...30
        case .aperture: return 1.4...22
        case .iso: return 100...51200
        case .whiteBalance: return 2500...9900
        case .focus: return 0...1
        }
    }
}

public struct SettingCapability: Equatable, Sendable {
    public var values: [Double]?
    public var range: ClosedRange<Double>
    /// Set when the connected camera cannot control this setting; shown next to the disabled control.
    public var unavailableReason: String?

    public init(values: [Double]? = nil, range: ClosedRange<Double>, unavailableReason: String? = nil) {
        self.values = values
        self.range = range
        self.unavailableReason = unavailableReason
    }

    /// Nearest value the camera accepts. Stepped lists are compared in stops (log scale).
    public func nearest(_ value: Double) -> Double {
        let clamped = min(max(value, range.lowerBound), range.upperBound)
        guard let values, !values.isEmpty else { return clamped }
        return values.min { abs(log($0) - log(clamped)) < abs(log($1) - log(clamped)) } ?? clamped
    }
}

@MainActor
public protocol Camera: AnyObject {
    var name: String { get }
    var isConnected: Bool { get }
    var isRecording: Bool { get }
    var framesTaken: Int { get }
    /// False when focus can only be nudged nearer or farther. GAP(cam-focus).
    var focusIsAbsolute: Bool { get }
    func connect() async throws
    func disconnect() async
    func capability(_ setting: CameraSetting) -> SettingCapability
    func value(_ setting: CameraSetting) -> Double
    func set(_ setting: CameraSetting, to value: Double) async throws
    func setRecording(_ on: Bool) async throws
    /// Takes one picture; returns when the camera reports the capture done.
    func trigger() async throws
}

/// Stand-in camera for the demo rig.
@MainActor
public final class SimCamera: Camera {
    public let name = "Demo camera"
    public private(set) var isConnected = false
    public private(set) var isRecording = false
    public private(set) var framesTaken = 0
    public let focusIsAbsolute = true                    // GAP(cam-focus)
    /// GAP(cam-latency): trigger to capture-done.
    public var captureLatency: Duration = .milliseconds(150)
    public private(set) var history: [(setting: CameraSetting, value: Double)] = []
    private var values: [CameraSetting: Double] = [
        .shutter: 1.0 / 50, .aperture: 2.8, .iso: 800, .whiteBalance: 5600, .focus: 0.5,
    ]

    public init() {}

    public func connect() async throws { isConnected = true }
    public func disconnect() async { isConnected = false; isRecording = false }

    public func capability(_ setting: CameraSetting) -> SettingCapability {
        SettingCapability(values: setting.standardValues, range: setting.standardRange)   // GAP(cam-properties)
    }

    public func value(_ setting: CameraSetting) -> Double { values[setting] ?? 0 }

    public func set(_ setting: CameraSetting, to value: Double) async throws {
        guard isConnected else { throw LinkError("camera is not connected") }
        let accepted = capability(setting).nearest(value)
        values[setting] = accepted
        history.append((setting, accepted))
    }

    public func setRecording(_ on: Bool) async throws {
        guard isConnected else { throw LinkError("camera is not connected") }
        isRecording = on
    }

    public func trigger() async throws {
        guard isConnected else { throw LinkError("camera is not connected") }
        try await Task.sleep(for: captureLatency)
        framesTaken += 1
    }
}
