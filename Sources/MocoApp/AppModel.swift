import AppKit
import MocoKit
import SwiftUI

/// SwiftUI has its own `Axis`; in this app the word always means a rig axis.
typealias Axis = MocoKit.Axis

/// State of one window: the shot being edited, the rig, the camera and playback.
@MainActor
final class AppModel: ObservableObject {
    @Published var shot = Shot.demo
    @Published var playhead: Double = 0
    @Published var selection: TrackTarget = .axis(.slide)
    @Published var selectedKey: Keyframe.ID?
    @Published var positions: [Axis: Double] = [:]
    @Published var measured: [Axis: Bool] = [:]
    @Published var battery: [DeviceKind: Int] = [:]
    @Published var deviceOpen: [DeviceKind: Bool] = [:]
    @Published var linked = false
    /// True when the devices report positions (a zero point is stored in them).
    @Published var zeroed = false
    /// Axes whose calibration is still a guess.
    @Published var uncalibrated: Set<Axis> = []
    @Published var cameraValues: [CameraSetting: Double] = [:]
    @Published var cameraConnected = false
    @Published var isRecording = false
    @Published var framesTaken = 0
    @Published var playerState: Player.State = .idle
    @Published var strategy: Player.Strategy = .streamedSpeed { didSet { player.strategy = strategy } }
    @Published var whiteBalanceLocked = false
    @Published var message: String?
    @Published var canUndo = false
    @Published var canRedo = false
    @Published var snap = true
    @Published var logLines: [String] = []

    enum RigKind: String, CaseIterable, Identifiable {
        case demo = "Demo rig"
        case bluetooth = "Zeapon over Bluetooth"
        var id: String { rawValue }
    }

    /// Which rig this window drives. The demo rig is simulated; the Bluetooth rig is the real
    /// slider and PONS behind the same types, with jog speed capped until it has been tested.
    @Published private(set) var rigKind: RigKind = .demo
    private(set) var rig: Rig
    private(set) var camera: Camera
    private(set) var player: Player
    var rigName: String { rigKind.rawValue }

    /// Control deflections -1...1 the user is holding right now.
    var jogDemand: [Axis: Double] = [:]
    private var jogApplied: [Axis: Double] = [:]
    private var loop: Task<Void, Never>?
    private var undoStack: [Shot] = []
    private var redoStack: [Shot] = []
    private var editing = false

    init() {
        rig = Rig(slider: nil, pons: nil)
        camera = SimCamera()
        player = Player(rig: rig, camera: camera)
        build(.demo)
    }

    private func build(_ kind: RigKind) {
        let slider: ZeaponDevice
        let pons: ZeaponDevice
        switch kind {
        case .demo:
            slider = ZeaponDevice(kind: .slider, link: SimLink(kind: .slider))
            pons = ZeaponDevice(kind: .pons, link: SimLink(kind: .pons))
        case .bluetooth:
            slider = ZeaponDevice(kind: .slider, link: BLELink(kind: .slider))
            pons = ZeaponDevice(kind: .pons, link: BLELink(kind: .pons))
            slider.maxJogPercent = 30
            pons.maxJogPercent = 30
        }
        rigKind = kind
        rig = Rig(slider: slider, pons: pons,
                  calibration: kind == .bluetooth ? CalibrationStore.load() : AxisCalibration.simulated)
        camera = SimCamera()                    // GAP(cam-transport): no real camera backend yet
        player = Player(rig: rig, camera: camera)
        player.strategy = strategy
        for device in [slider, pons] {
            device.log = { [weak self] entry in self?.append(entry) }
        }
        player.onChange = { [weak self] in self?.playerChanged() }
    }

    /// Switches between the demo rig and the real one. Everything is stopped first.
    func use(_ kind: RigKind) {
        guard kind != rigKind else { return }
        Task {
            jogDemand = [:]
            jogApplied = [:]
            await player.stop()
            await rig.disconnect()
            await camera.disconnect()
            battery = [:]
            build(kind)
            await connect()
        }
    }

    // MARK: lifecycle

    func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            await self?.connect()
            while !Task.isCancelled {
                guard let self else { return }
                await self.tick()
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    func connect() async {
        do {
            try await camera.connect()
            try await rig.connect()
            for device in rig.devices where device.isOpen {
                battery[device.kind] = try await device.info().battery
            }
        } catch {
            message = "Couldn't connect. \(error)"
        }
        refresh()
    }

    func disconnect(_ kind: DeviceKind) {
        Task {
            await player.stop()
            await (kind == .slider ? rig.slider : rig.pons)?.close()
            refresh()
        }
    }

    func reconnect() {
        Task { await connect() }
    }

    // MARK: zero point and calibration

    /// Makes the place where the rig stands zero. Clears the points stored in the devices.
    func setZero() {
        Task {
            do { try await rig.setZero() } catch { message = "Couldn't set the zero point. \(error)" }
            refresh()
        }
    }

    /// Runs one measured calibration move; nil (with a message) if it failed.
    func calibrationMove(_ axis: Axis, direction: Int, percent: Double, seconds: Double) async -> Rig.JogSample? {
        guard !isBusy else { return nil }
        do {
            let sample = try await rig.sampleJog(axis, direction: direction, percent: percent, seconds: seconds)
            refresh()
            return sample
        } catch is CancellationError {
            refresh()
            return nil                              // stopped by the user
        } catch {
            message = "The calibration move failed. \(error)"
            refresh()
            return nil
        }
    }

    /// Turns a measured move and the travel the user measured into the axis calibration, and saves it.
    func calibrate(_ axis: Axis, from sample: Rig.JogSample, travel: Double, towardsPositive: Bool) -> Bool {
        guard let updated = rig.calibration[axis]?.recalibrated(
            steps: sample.steps, speed: sample.speed, seconds: sample.seconds, direction: sample.direction,
            travel: travel, towardsPositive: towardsPositive) else {
            message = "That move can't be used: the device counted no steps, or the travel is zero."
            return false
        }
        rig.calibration[axis] = updated
        do { try CalibrationStore.save(rig.calibration) } catch { message = "Couldn't save the calibration. \(error)" }
        Task { try? await rig.measureAll(); refresh() }
        return true
    }

    private func tick() async {
        refresh()
        guard !player.state.isBusy else { return }
        for axis in Axis.allCases {
            let want = jogDemand[axis] ?? 0
            if want != (jogApplied[axis] ?? 0) {
                jogApplied[axis] = want
                do { try await rig.jog(axis, deflection: want) } catch { message = "Jog failed: \(error)" }
            }
        }
    }

    private func refresh() {
        for axis in Axis.allCases {
            positions[axis] = rig.position(axis)
            measured[axis] = rig.isMeasured(axis)
        }
        deviceOpen[.slider] = rig.slider?.isOpen ?? false
        deviceOpen[.pons] = rig.pons?.isOpen ?? false
        linked = rig.isLinked
        zeroed = rig.isZeroed
        uncalibrated = Set(rig.calibration.filter { $0.value.isProvisional }.keys)
        cameraConnected = camera.isConnected
        isRecording = camera.isRecording
        framesTaken = camera.framesTaken
        for setting in CameraSetting.allCases { cameraValues[setting] = camera.value(setting) }
    }

    private func playerChanged() {
        playerState = player.state
        if player.state.isBusy { playhead = player.time }
        if case .failed(let reason) = player.state { message = "Playback stopped: \(reason)" }
    }

    private func append(_ entry: LogEntry) {
        let arrow = entry.direction == .tx ? "->" : (entry.direction == .rx ? "<-" : "--")
        logLines.append("\(entry.device.rawValue) \(arrow) \(entry.text)")
        if logLines.count > 400 { logLines.removeFirst(200) }
    }

    // MARK: playback

    var isBusy: Bool { playerState.isBusy }

    func preview() { player.play(shot, record: false) }
    func runAndRecord() { player.play(shot, record: shot.mode == .video) }
    func backToStart() { playhead = 0; player.seek(shot, to: 0) }
    func seekRig() { player.seek(shot, to: playhead) }

    func stopAll() {
        jogDemand = [:]
        jogApplied = [:]
        Task { await player.stop(); refresh() }
    }

    // MARK: values and ranges

    func currentValue(_ target: TrackTarget) -> Double {
        switch target {
        case .axis(let axis): return positions[axis] ?? 0
        case .camera(let setting): return cameraValues[setting] ?? 0
        }
    }

    func range(_ target: TrackTarget) -> ClosedRange<Double> {
        switch target {
        case .axis(let axis): return rig.calibration[axis]?.range ?? 0...1
        case .camera(let setting): return camera.capability(setting).range
        }
    }

    /// Stepped camera settings are spaced in stops, so they sit on a log scale.
    private func isLog(_ target: TrackTarget) -> Bool { target.isStepped }

    /// 0...1 inside the target's range, for drawing.
    func normalized(_ target: TrackTarget, _ value: Double) -> Double {
        let r = range(target)
        let v = min(max(value, r.lowerBound), r.upperBound)
        if isLog(target) { return (log(v) - log(r.lowerBound)) / (log(r.upperBound) - log(r.lowerBound)) }
        return (v - r.lowerBound) / (r.upperBound - r.lowerBound)
    }

    func denormalized(_ target: TrackTarget, _ fraction: Double) -> Double {
        let r = range(target)
        let f = min(max(fraction, 0), 1)
        let value = isLog(target)
            ? exp(log(r.lowerBound) + f * (log(r.upperBound) - log(r.lowerBound)))
            : r.lowerBound + f * (r.upperBound - r.lowerBound)
        if case .camera(let setting) = target { return camera.capability(setting).nearest(value) }
        return value
    }

    func format(_ target: TrackTarget, _ value: Double) -> String {
        switch target {
        case .axis(let axis): return String(format: axis == .slide ? "%.0f %@" : "%.1f%@", value, axis.unit)
        case .camera(let setting): return setting.format(value)
        }
    }

    /// Frame grid for snapping: timelapse frames, or 25 per second.
    func snapped(_ time: Double) -> Double {
        let clamped = min(max(time, 0), shot.duration)
        guard snap else { return clamped }
        let step = shot.mode == .timelapse && shot.frameCount > 1 ? shot.duration / Double(shot.frameCount - 1) : 1.0 / 25
        return min((clamped / step).rounded() * step, shot.duration)
    }

    // MARK: editing with undo

    func beginEdit() {
        guard !editing else { return }
        editing = true
        pushUndo()
    }

    func endEdit() { editing = false }

    func edit(_ change: (inout Shot) -> Void) {
        if !editing { pushUndo() }
        change(&shot)
    }

    private func pushUndo() {
        undoStack.append(shot)
        if undoStack.count > 200 { undoStack.removeFirst() }
        redoStack.removeAll()
        canUndo = true
        canRedo = false
    }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(shot)
        shot = previous
        canUndo = !undoStack.isEmpty
        canRedo = true
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(shot)
        shot = next
        canUndo = true
        canRedo = !redoStack.isEmpty
    }

    // MARK: keyframes

    var keyTolerance: Double { max(shot.duration / 600, 0.02) }

    func hasKey(_ target: TrackTarget) -> Bool {
        shot.track(target)?.keyframe(at: playhead, tolerance: keyTolerance) != nil
    }

    /// Adds a keyframe at the playhead with the live value, or removes the one that is there.
    func toggleKey(_ target: TrackTarget) {
        let time = playhead, tolerance = keyTolerance, value = currentValue(target)
        edit { shot in
            shot.edit(target) { track in
                if let key = track.keyframe(at: time, tolerance: tolerance) {
                    track.removeKey(key.id)
                } else {
                    track.setKey(time: time, value: value, tolerance: tolerance)
                }
            }
        }
        selection = target
    }

    func setCamera(_ setting: CameraSetting, to value: Double) {
        Task {
            do { try await camera.set(setting, to: value) } catch { message = "Couldn't set \(setting.title.lowercased()): \(error)" }
            refresh()
        }
        let target = TrackTarget.camera(setting)
        if hasKey(target) {
            let time = playhead, tolerance = keyTolerance
            let accepted = camera.capability(setting).nearest(value)
            edit { $0.edit(target) { $0.setKey(time: time, value: accepted, tolerance: tolerance) } }
        }
    }

    /// Reads the current white balance and fixes it as a Kelvin value.
    func lockWhiteBalance(_ on: Bool) {
        whiteBalanceLocked = on
        if on { setCamera(.whiteBalance, to: camera.value(.whiteBalance)) }
    }

    // MARK: files

    func save() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = shot.name + ".moco.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try shot.encoded().write(to: url) } catch { message = "Couldn't save: \(error.localizedDescription)" }
    }

    func open() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let loaded = try Shot.decoded(from: Data(contentsOf: url))
            edit { $0 = loaded }
            playhead = 0
        } catch {
            message = "Couldn't open that file: \(error.localizedDescription)"
        }
    }
}
