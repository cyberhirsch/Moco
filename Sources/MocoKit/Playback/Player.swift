import Foundation

/// Plays a shot on a rig and a camera.
@MainActor
public final class Player {
    public enum Strategy: String, Sendable, CaseIterable {
        /// The app steers each axis along its curve with jog speed updates. Free curves.
        /// Needs GAP(jog-rate) and GAP(position-feedback) to hold on the real device.
        case streamedSpeed
        /// The curve is reduced to the firmware's stored points and run by the firmware,
        /// as the vendor app does. Straight moves between points.
        case firmwarePoints
    }

    public enum State: Equatable, Sendable {
        case idle
        case movingToStart
        case running
        case timelapse(frame: Int, of: Int)
        case failed(String)

        public var isBusy: Bool {
            switch self {
            case .idle, .failed: return false
            default: return true
            }
        }
    }

    public let rig: Rig
    public var camera: Camera?
    public var strategy: Strategy = .streamedSpeed
    /// GAP(jog-rate): speed updates per second in streamed playback.
    public var updateRate: Double = 20
    /// How strongly a position error is corrected, per second.
    public var correctionGain: Double = 3
    public private(set) var state: State = .idle { didSet { onChange?() } }
    /// Playhead in seconds on the shot's time axis.
    public private(set) var time: Double = 0 { didSet { onChange?() } }
    public var onChange: (() -> Void)?

    private var task: Task<Void, Never>?
    private let now: () -> TimeInterval

    public init(rig: Rig, camera: Camera? = nil,
                now: @escaping () -> TimeInterval = { Date().timeIntervalSinceReferenceDate }) {
        self.rig = rig
        self.camera = camera
        self.now = now
    }

    // MARK: control

    /// Starts playback. `record` starts and stops movie recording around a video run.
    public func play(_ shot: Shot, record: Bool) {
        guard !state.isBusy else { return }
        state = .movingToStart
        task = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                switch shot.mode {
                case .video: try await self.runVideo(shot, record: record)
                case .timelapse: try await self.runTimelapse(shot)
                }
                self.state = .idle
            } catch is CancellationError {
                self.state = .idle
            } catch {
                await self.halt()
                self.state = .failed(String(describing: error))
            }
        }
    }

    /// Waits until playback has ended. For tests and scripted use.
    public func finish() async {
        await task?.value
    }

    /// Stop all: halts playback, every axis and the recording. Works from any state.
    public func stop() async {
        task?.cancel()
        await halt()
        await task?.value
        task = nil
        if state.isBusy { state = .idle }
    }

    private func halt() async {
        await rig.stopAll()
        if let camera, camera.isRecording { try? await camera.setRecording(false) }
    }

    /// Moves the rig and camera to the shot's values at `time` (scrubbing, back to start).
    public func seek(_ shot: Shot, to time: Double) {
        guard !state.isBusy else { return }
        state = .movingToStart
        task = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.pose(shot, at: time)
            } catch {
                await self.halt()
            }
            self.state = .idle
        }
    }

    // MARK: shared steps

    private func pose(_ shot: Shot, at time: Double) async throws {
        self.time = time
        var targets: [Axis: Double] = [:]
        for (axis, track) in shot.motionTracks where rig.axes.contains(axis) {
            targets[axis] = track.value(at: time)
        }
        try await rig.move(to: targets)                          // all axes at once
        try await applyCamera(shot, at: time, force: true)
    }

    private var lastSent: [CameraSetting: Double] = [:]

    private func applyCamera(_ shot: Shot, at time: Double, force: Bool = false) async throws {
        guard let camera, camera.isConnected else { return }
        for (setting, track) in shot.cameraTracks {
            guard let value = track.value(at: time), camera.capability(setting).unavailableReason == nil else { continue }
            let wanted = camera.capability(setting).nearest(value)
            // Continuous settings change every tick; only send a change the camera would notice.
            let threshold = setting == .whiteBalance ? 50 : (setting == .focus ? 0.002 : 0)
            if force || lastSent[setting] == nil || abs(lastSent[setting]! - wanted) > threshold {
                try await camera.set(setting, to: wanted)
                lastSent[setting] = wanted
            }
        }
    }

    // MARK: video

    private func runVideo(_ shot: Shot, record: Bool) async throws {
        lastSent.removeAll()
        switch strategy {
        case .streamedSpeed:
            try await pose(shot, at: 0)
            try Task.checkCancellation()
            if record { try await camera?.setRecording(true) }
            state = .running
            try await stream(shot)
        case .firmwarePoints:
            try await loadPoints(shot)
            try await applyCamera(shot, at: 0, force: true)
            if record { try await camera?.setRecording(true) }
            state = .running
            let expected = try await rig.playTime() ?? shot.duration
            let clock = Task { @MainActor [weak self] in        // the firmware runs the move; follow it on the playhead
                guard let self else { return }
                let start = self.now()
                while !Task.isCancelled, self.now() - start < expected {
                    self.time = shot.duration * (self.now() - start) / max(expected, 0.01)
                    try? await Task.sleep(for: .milliseconds(50))
                }
            }
            defer { clock.cancel() }
            if try await !rig.runPoints(video: record) {
                throw LinkError("a device did not report the end of the run")
            }
        }
        time = shot.duration
        if record { try await camera?.setRecording(false) }
    }

    /// Follows every motion curve with speed commands: curve slope plus a correction towards the curve.
    private func stream(_ shot: Shot) async throws {
        let tracks = shot.motionTracks.filter { rig.axes.contains($0.axis) }
        let start = now()
        while true {
            try Task.checkCancellation()
            let t = now() - start
            if t >= shot.duration { break }
            for (axis, track) in tracks {
                guard let target = track.value(at: t) else { continue }
                let rate = track.rate(at: t) + correctionGain * (target - rig.position(axis))
                try await rig.drive(axis, rate: rate)
            }
            try await applyCamera(shot, at: t)
            time = t
            try await Task.sleep(for: .milliseconds(Int(1000 / max(updateRate, 1))))
        }
        try await rig.measureAll()
        var ends: [Axis: Double] = [:]                            // land exactly on the last keyframe
        for (axis, track) in tracks { ends[axis] = track.value(at: shot.duration) }
        try await rig.move(to: ends)
        try await applyCamera(shot, at: shot.duration, force: true)
    }

    /// Reduces the motion curves to at most six stored points, at the keyframe times.
    private func loadPoints(_ shot: Shot) async throws {
        var times = Set<Double>([0, shot.duration])
        for (_, track) in shot.motionTracks { track.keyframes.forEach { times.insert(min(max($0.time, 0), shot.duration)) } }
        var sorted = times.sorted()
        if sorted.count > 6 {                                    // the firmware stores six points
            sorted = (0..<6).map { shot.duration * Double($0) / 5 }
        }
        try await rig.cleanPoints()
        for (index, time) in sorted.enumerated() {
            var positions: [Axis: Double] = [:]
            for (axis, track) in shot.motionTracks { positions[axis] = track.value(at: time) }
            guard try await rig.setPoint(index: index, positions: positions) else {
                throw LinkError("a device did not confirm point \(index + 1)")
            }
        }
    }

    // MARK: timelapse

    /// Move, settle, set the camera, shoot, wait out the interval; once per frame.
    private func runTimelapse(_ shot: Shot) async throws {
        lastSent.removeAll()
        let count = max(shot.frameCount, 1)
        for frame in 0..<count {
            try Task.checkCancellation()
            let frameStart = now()
            try await pose(shot, at: shot.time(ofFrame: frame))
            state = .timelapse(frame: frame, of: count)
            try await Task.sleep(for: .milliseconds(Int(shot.settle * 1000)))
            try await camera?.trigger()
            state = .timelapse(frame: frame + 1, of: count)
            let rest = shot.interval - (now() - frameStart)
            if frame + 1 < count, rest > 0 {
                try await Task.sleep(for: .milliseconds(Int(rest * 1000)))
            }
        }
    }
}
