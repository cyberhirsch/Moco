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
    /// Keyframes selected on the selected track.
    @Published var selectedKeys: Set<Keyframe.ID> = []
    /// The selected keyframe when exactly one is selected.
    var selectedKey: Keyframe.ID? {
        get { selectedKeys.count == 1 ? selectedKeys.first : nil }
        set { selectedKeys = newValue.map { [$0] } ?? [] }
    }
    /// Tracks whose curves are not drawn.
    @Published var hiddenTracks: Set<TrackTarget> = []
    /// Scales the selected track's curve to its own keyframes instead of the axis's full travel.
    @Published var fitValues = false
    /// Draws the selected axis's speed under its curve.
    @Published var showSpeed = false
    /// The file the shot was opened from or last saved to.
    @Published private(set) var fileURL: URL?
    private var keyClipboard: [Keyframe] = []
    @Published var positions: [Axis: Double] = [:]
    @Published var measured: [Axis: Bool] = [:]
    /// The devices' own step count per axis as last reported (they report when an axis stops),
    /// nil for an axis that is not counting. For debugging and calibration.
    @Published var steps: [Axis: Int] = [:]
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
    /// True while a sheet is open that shows `message` itself; the main window's alert stays away.
    @Published var sheetShowsMessages = false
    @Published var canUndo = false
    @Published var canRedo = false
    @Published var snap = true
    @Published var logLines: [String] = []

    /// The devices in the list under Devices, at most one slider and one head.
    /// Starts as it was left: the preset or set of devices chosen last, empty the first time.
    @Published private(set) var devices: [DeviceChoice] = LastDevices.load()
    /// Built-in presets first, then the user's own.
    @Published private(set) var presets: [RigPreset] = RigPreset.builtIn + PresetStore.load()

    /// True when at least one device is real hardware.
    var usesRealRig: Bool { devices.contains { !$0.isSimulated } }
    /// The preset that matches the device list as it is now, if any.
    var currentPreset: RigPreset? { presets.first { Set($0.devices) == Set(devices) } }
    var userPresets: [RigPreset] { presets.filter { !RigPreset.builtIn.contains($0) } }

    private(set) var rig: Rig
    private(set) var camera: Camera
    private(set) var player: Player

    /// Everything sent to and received from the real devices, for diagnosing hardware behaviour.
    private let logFile = SessionLog()
    /// Connections to a real Sony camera; while it has one, `camera` is that instead of the simulated one.
    let sony = SonyController()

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
        shot.name = ""
        build()
        sony.model = self
    }

    /// Axes that sit on real hardware in the current device list.
    private var realAxes: Set<Axis> {
        var axes: Set<Axis> = []
        for device in devices where !device.isSimulated {
            axes.formUnion(device.kind == .slider ? [.slide, .pan] : [.tilt])
        }
        return axes
    }

    private func saveCalibration() throws {
        try CalibrationStore.update(rig.calibration.filter { realAxes.contains($0.key) })
    }

    /// Makes the rig and player for the device list as it is now.
    private func build() {
        func make(_ kind: DeviceKind) -> ZeaponDevice? {
            guard let choice = devices.first(where: { $0.kind == kind }) else { return nil }
            return ZeaponDevice(kind: kind, link: choice.isSimulated ? SimLink(kind: kind) : BLELink(kind: kind))
        }
        let slider = make(.slider)
        let pons = make(.pons)
        var calibration = AxisCalibration.simulated
        let measured = CalibrationStore.load()
        for axis in realAxes { calibration[axis] = measured[axis] }
        rig = Rig(slider: slider, pons: pons, calibration: calibration)
        // GAP(cam-transport): simulated until a Sony camera is connected in the camera section.
        if camera is SimCamera { camera = SimCamera() }
        player = Player(rig: rig, camera: camera)
        player.strategy = strategy
        for device in [slider, pons].compactMap({ $0 }) {
            device.log = { [weak self] entry in self?.append(entry) }
        }
        player.onChange = { [weak self] in self?.playerChanged() }
    }

    /// Replaces the device list. Everything is stopped and disconnected first, then the new set connects.
    private func setDevices(_ wanted: [DeviceChoice]) {
        var list: [DeviceChoice] = []
        for device in wanted {                              // one slider and one head; the later choice wins
            list.removeAll { $0.kind == device.kind }
            list.append(device)
        }
        list.sort { $0.kind == .slider && $1.kind != .slider }
        guard list != devices else { return }
        Task {
            jogDemand = [:]
            jogApplied = [:]
            await player.stop()
            await rig.disconnect()
            if camera is SimCamera { await camera.disconnect() }
            battery = [:]
            deviceOpen = [:]
            devices = list
            LastDevices.save(list)
            build()
            await connect()
        }
    }

    func add(_ device: DeviceChoice) { setDevices(devices + [device]) }
    func remove(_ device: DeviceChoice) { setDevices(devices.filter { $0 != device }) }
    func apply(_ preset: RigPreset) { setDevices(preset.devices) }

    /// Saves the devices that are connected now (or, if none is, the ones in the list) under a name.
    func savePreset(named rawName: String) {
        let name = rawName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        guard !RigPreset.builtIn.contains(where: { $0.name == name }) else {
            message = "\"\(name)\" is a built-in preset. Choose another name."
            return
        }
        let connected = devices.filter { deviceOpen[$0.kind] == true }
        let preset = RigPreset(name: name, devices: connected.isEmpty ? devices : connected)
        guard !preset.devices.isEmpty else {
            message = "There are no devices to save. Add one under Devices first."
            return
        }
        var own = userPresets.filter { $0.name != name }
        own.append(preset)
        do { try PresetStore.save(own) } catch { message = "Couldn't save the preset. \(error)" }
        presets = RigPreset.builtIn + own
    }

    func deletePreset(_ preset: RigPreset) {
        let own = userPresets.filter { $0 != preset }
        do { try PresetStore.save(own) } catch { message = "Couldn't delete the preset. \(error)" }
        presets = RigPreset.builtIn + own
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
            do {
                try await rig.setZero()
                if usesRealRig { try saveCalibration() }
            } catch {
                message = "Couldn't set the zero point. \(error)"
            }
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
        do { try saveCalibration() } catch { message = "Couldn't save the calibration. \(error)" }
        Task { try? await rig.measureAll(); refresh() }
        return true
    }

    /// Calibration switches the travel limits off, since it has to reach the real ends.
    func enforceLimits(_ on: Bool) {
        rig.limitsEnforced = on
        sheetShowsMessages = !on                    // the calibration sheet is open exactly while limits are off
    }

    /// Stops the axis and returns the device's step count there; nil (with a message) if it has none.
    func captureStep(_ axis: Axis) async -> Int? {
        jogDemand[axis] = 0
        jogApplied[axis] = 0
        let answered: Bool
        do {
            answered = try await rig.stop(axis) != nil
        } catch {
            message = "Couldn't read the \(axis.rawValue) position. \(error)"
            return nil
        }
        refresh()
        if rig.unreported.contains(axis) {
            message = "The \(axis.rawValue) axis does not report its position. Set the zero point first."
            return nil
        }
        // Without an answer the last known step would be stale, and a stale value calibrates wrongly.
        guard answered, let step = rig.lastStep[axis] else {
            message = "The \(axis.rawValue) axis did not answer when asked for its position. Check that it is still connected, then press It's there again."
            return nil
        }
        return step
    }

    /// Calibrates an axis from two positions the user drove it to, and saves the result.
    func calibrate(_ axis: Axis, stepA: Int, unitsA: Double, stepB: Int, unitsB: Double,
                   range: ClosedRange<Double>? = nil) -> Bool {
        guard let updated = rig.calibration[axis]?.recalibrated(stepA: stepA, unitsA: unitsA, stepB: stepB,
                                                                unitsB: unitsB, range: range) else {
            message = "The \(axis.rawValue) axis read \(stepA.formatted()) steps at the first position and \(stepB.formatted()) at the second, so there is nothing to calibrate from. Jog it to the second position and try again."
            return false
        }
        rig.calibration[axis] = updated
        do { try saveCalibration() } catch { message = "Couldn't save the calibration. \(error)" }
        Task { try? await rig.measureAll(); refresh() }
        return true
    }

    private func tick() async {
        await rig.guardLimits()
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
            steps[axis] = rig.unreported.contains(axis) ? nil : rig.lastStep[axis]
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

    /// Swaps the camera the panels and the player use; nil goes back to the simulated one.
    func useCamera(_ replacement: Camera?) {
        let next = replacement ?? SimCamera()
        camera = next
        player.camera = next
        whiteBalanceLocked = false
        Task {
            if replacement == nil { try? await next.connect() }
            refresh()
        }
    }

    func appendLog(_ line: String) {
        logLines.append(line)
        logFile.write(line)
        if logLines.count > 400 { logLines.removeFirst(200) }
    }

    private func append(_ entry: LogEntry) {
        let arrow = entry.direction == .tx ? "->" : (entry.direction == .rx ? "<-" : "--")
        logLines.append("\(entry.device.rawValue) \(arrow) \(entry.text)")
        logFile.write("\(entry.device.rawValue) \(arrow) \(entry.text)")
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

    // MARK: keyframe navigation and editing

    /// Moves the playhead to the next or previous keyframe: on one track, or on any track with nil.
    /// The rig follows, as it does after scrubbing.
    func jumpKey(_ target: TrackTarget?, forward: Bool) {
        let tracks = target.map { [shot.track($0)].compactMap { $0 } } ?? shot.tracks
        let tolerance = keyTolerance
        var best: (time: Double, track: Track, key: Keyframe)?
        for track in tracks {
            for key in track.keyframes {
                let ahead = forward ? key.time > playhead + tolerance : key.time < playhead - tolerance
                guard ahead else { continue }
                if let current = best, forward ? key.time >= current.time : key.time <= current.time { continue }
                best = (key.time, track, key)
            }
        }
        guard let best else { return }
        playhead = best.time
        if target != nil || best.track.target == selection {
            selection = best.track.target
            selectedKeys = [best.key.id]
        }
        if !isBusy { seekRig() }
    }

    private var selectedTrackKeys: [Keyframe] {
        (shot.track(selection)?.keyframes ?? []).filter { selectedKeys.contains($0.id) }
    }

    func selectAllKeys() {
        selectedKeys = Set((shot.track(selection)?.keyframes ?? []).map(\.id))
    }

    func deleteSelectedKeys() {
        let ids = selectedKeys, target = selection
        guard !ids.isEmpty else { return }
        edit { shot in shot.edit(target) { track in ids.forEach { track.removeKey($0) } } }
        selectedKeys = []
    }

    func copyKeys() {
        keyClipboard = selectedTrackKeys
    }

    var canPasteKeys: Bool { !keyClipboard.isEmpty }

    /// Pastes the copied keyframes onto the selected track, the first one at the playhead.
    func pasteKeys() {
        guard let first = keyClipboard.map(\.time).min() else { return }
        let target = selection, offset = playhead - first, limit = shot.duration, range = range(target)
        var created: Set<Keyframe.ID> = []
        let copies = keyClipboard
        edit { shot in
            shot.edit(target) { track in
                for key in copies where key.time + offset <= limit + 0.0001 {
                    let value = min(max(key.value, range.lowerBound), range.upperBound)
                    let id = track.setKey(time: key.time + offset, value: value, interpolation: key.interpolation)
                    track.update(id) { $0.outgoing = key.outgoing; $0.incoming = key.incoming }
                    created.insert(id)
                }
            }
        }
        selectedKeys = created
    }

    /// Sets time and value of one keyframe from typed numbers.
    func setKey(_ id: Keyframe.ID, time: Double? = nil, value: Double? = nil) {
        let target = selection
        guard let key = shot.track(target)?.keyframes.first(where: { $0.id == id }) else { return }
        let range = range(target)
        var newValue = min(max(value ?? key.value, range.lowerBound), range.upperBound)
        if case .camera(let setting) = target { newValue = camera.capability(setting).nearest(newValue) }
        let newTime = min(max(time ?? key.time, 0), shot.duration)
        edit { shot in shot.edit(target) { $0.moveKey(id, time: newTime, value: newValue) } }
    }

    /// Moves the selected keyframes by whole frames in time and by small steps in value.
    func nudgeSelectedKeys(frames: Int, valueSteps: Int) {
        let target = selection
        let chosen = selectedTrackKeys
        guard !chosen.isEmpty else { return }
        let frame = shot.mode == .timelapse && shot.frameCount > 1 ? shot.duration / Double(shot.frameCount - 1) : 1.0 / 25
        let dt = Double(frames) * frame
        let band = displayRange(target), range = range(target)
        let dv = target.isStepped ? 0 : Double(valueSteps) * (band.upperBound - band.lowerBound) / 200
        let order = chosen.sorted { dt > 0 ? $0.time > $1.time : $0.time < $1.time }
        let duration = shot.duration
        edit { shot in
            shot.edit(target) { track in
                for key in order {
                    track.moveKey(key.id, time: min(max(key.time + dt, 0), duration),
                                  value: min(max(key.value + dv, range.lowerBound), range.upperBound))
                }
            }
        }
    }

    func setInterpolation(_ interpolation: Interpolation) {
        let target = selection, ids = selectedKeys
        guard let before = shot.track(target) else { return }
        edit { shot in
            shot.edit(target) { track in
                for (index, key) in before.keyframes.enumerated() where ids.contains(key.id) {
                    let next = index + 1 < before.keyframes.count ? before.keyframes[index + 1] : nil
                    track.update(key.id) { changed in
                        changed.interpolation = interpolation
                        if interpolation == .bezier, changed.outgoing.dt == 0, let next {
                            changed.outgoing = .init(dt: (next.time - changed.time) / 3, dv: 0)
                        }
                    }
                    if interpolation == .bezier, let next, next.incoming.dt == 0 {
                        track.update(next.id) { $0.incoming = .init(dt: -(next.time - key.time) / 3, dv: 0) }
                    }
                }
            }
        }
    }

    enum HandleShape { case flat, smooth }

    /// Reshapes the bezier handles of the selected keyframes: flat (no overshoot, eases to a stop)
    /// or smooth (the curve passes through at the slope between its neighbours).
    func shapeHandles(_ shape: HandleShape) {
        let target = selection, ids = selectedKeys
        guard let before = shot.track(target), !target.isStepped else { return }
        let keys = before.keyframes
        edit { shot in
            shot.edit(target) { track in
                for (index, key) in keys.enumerated() where ids.contains(key.id) {
                    let previous = index > 0 ? keys[index - 1] : nil
                    let next = index + 1 < keys.count ? keys[index + 1] : nil
                    var slope = 0.0
                    if shape == .smooth, let previous, let next, next.time > previous.time {
                        slope = (next.value - previous.value) / (next.time - previous.time)
                    }
                    track.update(key.id) { changed in
                        if let next {
                            let dt = (next.time - key.time) / 3
                            changed.interpolation = .bezier
                            changed.outgoing = .init(dt: dt, dv: slope * dt)
                        }
                        if let previous {
                            let dt = (key.time - previous.time) / 3
                            changed.incoming = .init(dt: -dt, dv: -slope * dt)
                        }
                    }
                    // The handle into this keyframe only shapes the curve if the segment before it is a bezier.
                    if let previous, previous.interpolation != .bezier, previous.interpolation != .hold {
                        track.update(previous.id) { changed in
                            changed.interpolation = .bezier
                            if changed.outgoing.dt == 0 { changed.outgoing = .init(dt: (key.time - previous.time) / 3, dv: 0) }
                        }
                    }
                    if let next, next.incoming.dt == 0 {
                        track.update(next.id) { $0.incoming = .init(dt: -(next.time - key.time) / 3, dv: 0) }
                    }
                }
            }
        }
    }

    enum Easing: String, CaseIterable, Identifiable {
        case easeIn = "Ease in", easeOut = "Ease out", easeInOut = "Ease in and out"
        var id: String { rawValue }
    }

    /// Shapes the segment after each selected keyframe as a standard easing curve.
    func applyEasing(_ easing: Easing) {
        let target = selection, ids = selectedKeys
        guard let before = shot.track(target), !target.isStepped else { return }
        let keys = before.keyframes
        edit { shot in
            shot.edit(target) { track in
                for (index, key) in keys.enumerated() where ids.contains(key.id) && index + 1 < keys.count {
                    let next = keys[index + 1]
                    let span = next.time - key.time
                    let slowStart = easing != .easeOut, slowEnd = easing != .easeIn
                    track.update(key.id) { changed in
                        changed.interpolation = .bezier
                        changed.outgoing = .init(dt: span * (slowStart ? 0.42 : 0.001), dv: slowStart ? 0 : (next.value - key.value) * 0.001)
                    }
                    track.update(next.id) { changed in
                        changed.incoming = .init(dt: -span * (slowEnd ? 0.42 : 0.001), dv: slowEnd ? 0 : -(next.value - key.value) * 0.001)
                    }
                }
            }
        }
    }

    /// The value band the curve editor shows for a track: its full range, or with "fit" the span
    /// of the selected track's own keyframes with some air around it.
    func displayRange(_ target: TrackTarget) -> ClosedRange<Double> {
        let full = range(target)
        guard fitValues, target == selection, !target.isStepped,
              let values = shot.track(target)?.keyframes.map(\.value), let low = values.min(), let high = values.max() else {
            return full
        }
        let span = max(high - low, (full.upperBound - full.lowerBound) * 0.02)
        let middle = (high + low) / 2
        return (middle - span * 0.65)...(middle + span * 0.65)
    }

    /// Fastest the axis can go, in mm/s or degrees/s; nil for camera tracks.
    func maxRate(_ target: TrackTarget) -> Double? {
        guard case .axis(let axis) = target, let calibration = rig.calibration[axis] else { return nil }
        return calibration.maxRate(rig.device(for: axis)?.kind ?? (axis == .tilt ? .pons : .slider))
    }

    // MARK: files

    /// Starts an empty shot. Undo brings the previous one back.
    func newShot() {
        edit { $0 = Shot(name: "", duration: $0.duration) }
        fileURL = nil
        playhead = 0
        selectedKeys = []
    }

    /// Saves to the file the shot came from, or asks where if it has none yet.
    func save() {
        guard let fileURL else { return saveAs() }
        write(to: fileURL)
    }

    func saveAs() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = (shot.name.isEmpty ? "Untitled" : shot.name) + ".moco.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if shot.name.isEmpty {
            shot.name = url.lastPathComponent.replacingOccurrences(of: ".moco.json", with: "").replacingOccurrences(of: ".json", with: "")
        }
        write(to: url)
    }

    private func write(to url: URL) {
        do {
            try shot.encoded().write(to: url, options: .atomic)
            fileURL = url
        } catch {
            message = "Couldn't save: \(error.localizedDescription)"
        }
    }

    func open() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let loaded = try Shot.decoded(from: Data(contentsOf: url))
            edit { $0 = loaded }
            fileURL = url
            playhead = 0
            selectedKeys = []
        } catch {
            message = "Couldn't open that file: \(error.localizedDescription)"
        }
    }
}
