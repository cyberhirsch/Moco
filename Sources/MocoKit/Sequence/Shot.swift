import Foundation

/// What a track controls.
public enum TrackTarget: Hashable, Sendable, Identifiable, Codable {
    case axis(Axis)
    case camera(CameraSetting)

    public var id: String {
        switch self {
        case .axis(let axis): return "axis." + axis.rawValue
        case .camera(let setting): return "camera." + setting.rawValue
        }
    }

    public var title: String {
        switch self {
        case .axis(let axis): return axis.title
        case .camera(let setting): return setting.title
        }
    }

    public var isStepped: Bool {
        if case .camera(let setting) = self { return setting.isStepped }
        return false
    }

    public init?(id: String) {
        let parts = id.split(separator: ".", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return nil }
        if parts[0] == "axis", let axis = Axis(rawValue: parts[1]) { self = .axis(axis) }
        else if parts[0] == "camera", let setting = CameraSetting(rawValue: parts[1]) { self = .camera(setting) }
        else { return nil }
    }

    public init(from decoder: Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        guard let target = TrackTarget(id: text) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "unknown track \(text)"))
        }
        self = target
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(id)
    }

    public static let all: [TrackTarget] = Axis.allCases.map { .axis($0) } + CameraSetting.allCases.map { .camera($0) }
}

/// How the value travels from a keyframe to the next one.
public enum Interpolation: String, Codable, Sendable, CaseIterable {
    case linear, ease, bezier, hold
}

public struct Keyframe: Codable, Equatable, Sendable, Identifiable {
    public var id = UUID()
    public var time: Double
    public var value: Double
    public var interpolation: Interpolation
    /// Bezier handles relative to the keyframe: (seconds, value). `outgoing` shapes the segment
    /// after this keyframe, `incoming` the one before it.
    public var outgoing: Handle
    public var incoming: Handle

    public struct Handle: Codable, Equatable, Sendable {
        public var dt: Double
        public var dv: Double
        public init(dt: Double = 0, dv: Double = 0) { self.dt = dt; self.dv = dv }
    }

    public init(time: Double, value: Double, interpolation: Interpolation = .ease,
                outgoing: Handle = Handle(), incoming: Handle = Handle()) {
        self.time = time
        self.value = value
        self.interpolation = interpolation
        self.outgoing = outgoing
        self.incoming = incoming
    }
}

public struct Track: Codable, Equatable, Sendable, Identifiable {
    public var target: TrackTarget
    public private(set) var keyframes: [Keyframe]

    public var id: String { target.id }

    public init(target: TrackTarget, keyframes: [Keyframe] = []) {
        self.target = target
        self.keyframes = keyframes.sorted { $0.time < $1.time }
    }

    // MARK: evaluation

    /// Value at `time`, nil for a track without keyframes. Before the first and after the last
    /// keyframe the value holds.
    public func value(at time: Double) -> Double? {
        guard let first = keyframes.first, let last = keyframes.last else { return nil }
        if time <= first.time { return first.value }
        if time >= last.time { return last.value }
        guard let index = keyframes.lastIndex(where: { $0.time <= time }), index + 1 < keyframes.count else {
            return last.value
        }
        let a = keyframes[index], b = keyframes[index + 1]
        let span = b.time - a.time
        guard span > 0 else { return b.value }
        let u = (time - a.time) / span
        switch target.isStepped ? .hold : a.interpolation {
        case .hold:
            return a.value
        case .linear:
            return a.value + (b.value - a.value) * u
        case .ease:
            return a.value + (b.value - a.value) * (u * u * (3 - 2 * u))
        case .bezier:
            return Self.bezier(a, b, time: time)
        }
    }

    /// Change per second at `time`. Streamed playback uses it as the speed to command.
    public func rate(at time: Double) -> Double {
        let h = 0.005
        guard let before = value(at: time - h), let after = value(at: time + h) else { return 0 }
        return (after - before) / (2 * h)
    }

    /// Cubic bezier in (time, value). Handle times are clamped into the segment so the curve
    /// never runs backwards in time; the parameter for a given time is found by bisection.
    static func bezier(_ a: Keyframe, _ b: Keyframe, time: Double) -> Double {
        let span = b.time - a.time
        let x1 = a.time + min(max(a.outgoing.dt, 0), span)
        let x2 = b.time + max(min(b.incoming.dt, 0), -span)
        let y1 = a.value + a.outgoing.dv
        let y2 = b.value + b.incoming.dv
        func cubic(_ p0: Double, _ p1: Double, _ p2: Double, _ p3: Double, _ s: Double) -> Double {
            let r = 1 - s
            return r * r * r * p0 + 3 * r * r * s * p1 + 3 * r * s * s * p2 + s * s * s * p3
        }
        var low = 0.0, high = 1.0
        for _ in 0..<40 {
            let mid = (low + high) / 2
            if cubic(a.time, x1, x2, b.time, mid) < time { low = mid } else { high = mid }
        }
        return cubic(a.value, y1, y2, b.value, (low + high) / 2)
    }

    // MARK: editing

    public func keyframe(at time: Double, tolerance: Double = 0.02) -> Keyframe? {
        keyframes.first { abs($0.time - time) <= tolerance }
    }

    /// Adds a keyframe, or replaces the value of one already at that time.
    @discardableResult
    public mutating func setKey(time: Double, value: Double, interpolation: Interpolation? = nil,
                                tolerance: Double = 0.02) -> Keyframe.ID {
        if let index = keyframes.firstIndex(where: { abs($0.time - time) <= tolerance }) {
            keyframes[index].value = value
            if let interpolation { keyframes[index].interpolation = interpolation }
            return keyframes[index].id
        }
        let key = Keyframe(time: time, value: value, interpolation: interpolation ?? (target.isStepped ? .hold : .ease))
        keyframes.append(key)
        keyframes.sort { $0.time < $1.time }
        return key.id
    }

    public mutating func removeKey(_ id: Keyframe.ID) {
        keyframes.removeAll { $0.id == id }
    }

    /// Moves a keyframe. It cannot pass its neighbours.
    public mutating func moveKey(_ id: Keyframe.ID, time: Double, value: Double, minimumGap: Double = 0.01) {
        guard let index = keyframes.firstIndex(where: { $0.id == id }) else { return }
        let low = index > 0 ? keyframes[index - 1].time + minimumGap : -Double.infinity
        let high = index + 1 < keyframes.count ? keyframes[index + 1].time - minimumGap : Double.infinity
        keyframes[index].time = min(max(time, low), high)
        keyframes[index].value = value
    }

    public mutating func update(_ id: Keyframe.ID, _ change: (inout Keyframe) -> Void) {
        guard let index = keyframes.firstIndex(where: { $0.id == id }) else { return }
        let time = keyframes[index].time
        change(&keyframes[index])
        keyframes[index].time = time          // time changes go through moveKey
    }
}

/// One programmed move: tracks over time, as a document.
public struct Shot: Codable, Equatable, Sendable {
    public enum Mode: String, Codable, Sendable, CaseIterable { case video, timelapse }

    public static let currentVersion = 1
    public var version = Shot.currentVersion
    public var name: String
    /// Length of the move in seconds (video), or of the resulting clip's motion path (timelapse).
    public var duration: Double
    public var mode: Mode
    public var frameCount: Int
    /// Seconds from one timelapse frame to the next.
    public var interval: Double
    /// Seconds to wait after a move before the shutter fires.
    public var settle: Double
    public var tracks: [Track]

    public init(name: String = "Untitled", duration: Double = 12, mode: Mode = .video,
                frameCount: Int = 300, interval: Double = 4, settle: Double = 0.5, tracks: [Track] = []) {
        self.name = name
        self.duration = duration
        self.mode = mode
        self.frameCount = frameCount
        self.interval = interval
        self.settle = settle
        self.tracks = tracks
    }

    public func track(_ target: TrackTarget) -> Track? {
        tracks.first { $0.target == target }
    }

    public func value(_ target: TrackTarget, at time: Double) -> Double? {
        track(target)?.value(at: time)
    }

    /// Changes a track in place, creating it if needed. Tracks left without keyframes are removed.
    public mutating func edit(_ target: TrackTarget, _ change: (inout Track) -> Void) {
        var track = self.track(target) ?? Track(target: target)
        change(&track)
        tracks.removeAll { $0.target == target }
        if !track.keyframes.isEmpty {
            tracks.append(track)
            tracks.sort { (TrackTarget.all.firstIndex(of: $0.target) ?? 0) < (TrackTarget.all.firstIndex(of: $1.target) ?? 0) }
        }
    }

    public var motionTracks: [(axis: Axis, track: Track)] {
        tracks.compactMap { track in
            if case .axis(let axis) = track.target { return (axis, track) }
            return nil
        }
    }

    public var cameraTracks: [(setting: CameraSetting, track: Track)] {
        tracks.compactMap { track in
            if case .camera(let setting) = track.target { return (setting, track) }
            return nil
        }
    }

    /// Time on the motion path for timelapse frame `index` (0-based).
    public func time(ofFrame index: Int) -> Double {
        frameCount > 1 ? duration * Double(index) / Double(frameCount - 1) : 0
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    public static func decoded(from data: Data) throws -> Shot {
        let shot = try JSONDecoder().decode(Shot.self, from: data)
        guard shot.version <= currentVersion else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "file is from a newer version of Moco"))
        }
        return shot
    }

    /// A small example so the app opens with something to look at.
    public static var demo: Shot {
        var shot = Shot(name: "Demo move", duration: 12)
        shot.edit(.axis(.slide)) { $0.setKey(time: 0, value: 100); $0.setKey(time: 5.5, value: 520); $0.setKey(time: 12, value: 1000) }
        shot.edit(.axis(.pan)) { $0.setKey(time: 0, value: 25); $0.setKey(time: 6, value: 0); $0.setKey(time: 12, value: -30) }
        shot.edit(.axis(.tilt)) { $0.setKey(time: 0, value: -5); $0.setKey(time: 12, value: 8) }
        shot.edit(.camera(.focus)) { $0.setKey(time: 0, value: 0.2); $0.setKey(time: 7, value: 0.8); $0.setKey(time: 12, value: 0.8) }
        shot.edit(.camera(.aperture)) { $0.setKey(time: 0, value: 2.8); $0.setKey(time: 8, value: 5.6) }
        return shot
    }
}
