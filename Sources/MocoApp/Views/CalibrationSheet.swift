import MocoKit
import SwiftUI

/// Zero point and calibration controls for the real rig, shown under the device list.
struct RigSetupSection: View {
    @EnvironmentObject var model: AppModel
    @State private var showCalibration = false
    @State private var confirmZero = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !model.zeroed {
                Text("No zero point yet, so the rig can't say where it is. Moves to a position are off until one is set.")
                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            } else if !model.uncalibrated.isEmpty {
                Text("Not calibrated: \(model.uncalibrated.map(\.title).sorted().joined(separator: ", ")). Positions are rough guesses.")
                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Set zero here") { confirmZero = true }
                Button("Calibrate…") { showCalibration = true }
            }
            .controlSize(.small)
            .disabled(model.isBusy)
        }
        .confirmationDialog("Make this position zero on every axis?", isPresented: $confirmZero) {
            Button("Set zero and clear stored points", role: .destructive) { model.setZero() }
        } message: {
            Text("The slider and head count their position from a point stored in them. Setting zero deletes the points saved in the devices and stores a new first point where the rig stands now.")
        }
        .sheet(isPresented: $showCalibration) {
            CalibrationSheet().environmentObject(model)
        }
    }
}

/// The calibration window: by reference positions (the default) or by one measured move.
struct CalibrationSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var byPositions = true

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Calibrate").font(.title3.bold())
                Spacer()
                Picker("Method", selection: $byPositions) {
                    Text("By positions").tag(true)
                    Text("By a measured move").tag(false)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 300)
            }
            if !model.zeroed {
                Label("Set the zero point first (Devices, Set zero here). Without it the rig does not count steps.",
                      systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            if byPositions {
                ReferenceCalibration()
            } else {
                MeasuredMoveCalibration()
            }
            // The main window's message box cannot appear over this sheet, so problems are shown here.
            if let message = model.message {
                HStack(alignment: .top) {
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                    Spacer()
                    Button("Dismiss") { model.message = nil }.controlSize(.small)
                }
            }
            HStack {
                Spacer()
                Button("Done") { model.stopAll(); model.message = nil; dismiss() }
            }
        }
        .padding(20)
        .frame(width: 580)
        .onAppear { model.enforceLimits(false) }
        .onDisappear { model.enforceLimits(true) }
    }
}

/// Calibration from positions the user can judge by eye: both ends of the rail, the head level
/// and tipped up by a right angle, the head forward and turned right by a right angle.
struct ReferenceCalibration: View {
    @EnvironmentObject var model: AppModel

    private enum Stage: Int, CaseIterable {
        case slideRight, tiltLevel, tiltUp, panForward, panRight, slideLeft, finished

        var axis: Axis {
            switch self {
            case .slideRight, .slideLeft, .finished: return .slide
            case .tiltLevel, .tiltUp: return .tilt
            case .panForward, .panRight: return .pan
            }
        }

        var title: String {
            switch self {
            case .slideRight: return "Slider to the far right"
            case .tiltLevel: return "Head level"
            case .tiltUp: return "Tip the head up"
            case .panForward: return "Head facing forward"
            case .panRight: return "Turn the head right"
            case .slideLeft: return "Slider to the far left"
            case .finished: return "Calibrated"
            }
        }

        var instruction: String {
            switch self {
            case .slideRight: return "Jog the carriage all the way to the right end of the rail and let go when it reaches the end."
            case .tiltLevel: return "Jog the tilt until the camera is exactly level. A phone with a level app on top of the camera helps."
            case .tiltUp: return "Jog the tilt up until the camera points straight up, a right angle from level."
            case .panForward: return "Jog the pan until the camera faces straight forward, square to the rail."
            case .panRight: return "Jog the pan to the right until the camera points along the rail, a right angle from forward."
            case .slideLeft: return "Jog the carriage all the way to the left end of the rail, then enter how far it is from one end to the other."
            case .finished: return "All three axes are calibrated and saved. Zero is the left end of the rail, the head level and facing forward."
            }
        }
    }

    @State private var stage: Stage = .slideRight
    @State private var captured: [Stage: Int] = [:]
    @State private var tiltAngle = "90"
    @State private var panAngle = "90"
    @State private var railLength = "1000"
    @State private var working = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Drive the rig to each position with the control below, then confirm. Moco reads the rig's own step count at every position. Directions are as seen from behind the camera.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 4) {
                ForEach(Stage.allCases.filter { $0 != .finished }, id: \.self) { item in
                    HStack(spacing: 6) {
                        Image(systemName: item.rawValue < stage.rawValue ? "checkmark.circle.fill"
                              : (item == stage ? "arrow.right.circle.fill" : "circle"))
                            .foregroundStyle(item.rawValue < stage.rawValue ? Color.green
                                             : (item == stage ? Color.accentColor : Color.secondary))
                        Text("\(item.rawValue + 1). \(item.title)")
                            .fontWeight(item == stage ? .semibold : .regular)
                            .foregroundStyle(item.rawValue > stage.rawValue ? Color.secondary : Color.primary)
                        if let step = captured[item] {
                            Spacer()
                            Text("\(step.formatted()) steps").font(.caption).monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                }
            }

            Divider()

            Text(stage.instruction).fixedSize(horizontal: false, vertical: true)

            if stage != .finished {
                HStack(alignment: .center, spacing: 16) {
                    jogControl
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 4) {
                            Text("\(stage.axis.title) reads").font(.caption).foregroundStyle(.secondary)
                            StepReadout(axis: stage.axis)
                        }
                        entryField
                        HStack {
                            Button(working ? "Reading…" : "It's there") { confirm() }
                                .buttonStyle(.borderedProminent)
                                .disabled(working || !model.zeroed || model.isBusy)
                            Button("Back") { back() }.disabled(working || stage == .slideRight)
                            Button("Skip axis") { skip() }.disabled(working)
                                .help("Leaves this axis as it is and goes on to the next one")
                            Button("Stop", role: .destructive) { model.stopAll() }
                                .keyboardShortcut(.cancelAction)
                        }
                    }
                }
            } else {
                Button("Start over") { stage = .slideRight; captured = [:] }
            }
        }
        .onDisappear { model.stopAll() }
    }

    /// The jog control for the axis of the current stage.
    @ViewBuilder private var jogControl: some View {
        switch stage.axis {
        case .slide:
            VStack(spacing: 4) {
                JogStrip { x in model.jogDemand[.slide] = x }
                Text("Slide").font(.caption).foregroundStyle(.secondary)
            }
        case .pan:
            VStack(spacing: 4) {
                JogStrip { x in model.jogDemand[.pan] = x }
                Text("Pan").font(.caption).foregroundStyle(.secondary)
            }
        case .tilt:
            VStack(spacing: 4) {
                JogPad { _, y in model.jogDemand[.tilt] = y }
                Text("Tilt (drag up or down)").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var entryField: some View {
        switch stage {
        case .tiltUp:
            field("Angle from level", $tiltAngle, "degrees")
        case .panRight:
            field("Angle from forward", $panAngle, "degrees")
        case .slideLeft:
            field("Rail travel, end to end", $railLength, "mm")
        default:
            EmptyView()
        }
    }

    private func field(_ label: String, _ text: Binding<String>, _ unit: String) -> some View {
        HStack {
            Text(label)
            TextField(label, text: text).textFieldStyle(.roundedBorder).frame(width: 80)
                .multilineTextAlignment(.trailing).labelsHidden()
            Text(unit).foregroundStyle(.secondary)
        }
    }

    private func number(_ text: String) -> Double? {
        guard let value = Double(text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")),
              value > 0 else { return nil }
        return value
    }

    /// Jumps past the current axis without changing its calibration.
    private func skip() {
        model.jogDemand = [:]
        switch stage {
        case .slideRight: stage = .tiltLevel
        case .tiltLevel, .tiltUp: stage = .panForward
        case .panForward, .panRight: stage = .slideLeft
        case .slideLeft, .finished: stage = .finished
        }
    }

    private func back() {
        guard let previous = Stage(rawValue: stage.rawValue - 1) else { return }
        captured[previous] = nil
        stage = previous
    }

    /// Reads the position for the current stage and, where a pair is complete, calibrates that axis.
    private func confirm() {
        let current = stage
        working = true
        model.message = nil
        Task {
            defer { working = false }
            guard let step = await model.captureStep(current.axis) else { return }
            var ok = true
            switch current {
            case .tiltUp:
                guard let angle = number(tiltAngle), let level = captured[.tiltLevel] else {
                    model.message = "Enter the angle the head was tipped up, in degrees."
                    return
                }
                ok = model.calibrate(.tilt, stepA: level, unitsA: 0, stepB: step, unitsB: angle, range: -90...90)
            case .panRight:
                guard let angle = number(panAngle), let forward = captured[.panForward] else {
                    model.message = "Enter the angle the head was turned, in degrees."
                    return
                }
                ok = model.calibrate(.pan, stepA: forward, unitsA: 0, stepB: step, unitsB: angle, range: -180...180)
            case .slideLeft:
                guard let right = captured[.slideRight] else {
                    model.message = "The right end of the rail was skipped, so the slide can't be calibrated in this pass. Press Start over or Skip axis."
                    return
                }
                guard let length = number(railLength) else {
                    model.message = "Enter the rail travel from end to end, in mm."
                    return
                }
                ok = model.calibrate(.slide, stepA: step, unitsA: 0, stepB: right, unitsB: length, range: 0...length)
            default:
                break
            }
            guard ok, let next = Stage(rawValue: current.rawValue + 1) else { return }
            captured[current] = step
            stage = next
        }
    }
}

/// Walks the user through measuring one axis: mark, move, measure, save.
struct MeasuredMoveCalibration: View {
    @EnvironmentObject var model: AppModel

    @State private var axis: Axis = .slide
    @State private var percent = 30.0
    @State private var seconds = 6.0
    @State private var otherDirection = false
    @State private var sample: Rig.JogSample?
    @State private var moveTask: Task<Void, Never>?
    @State private var travelText = ""
    @State private var towardsPositive = true
    @State private var saved: String?

    private struct Guide {
        let prepare: [String]
        let measure: String
        let positive: String
        let negative: String
        let seconds: Double
        let percent: Double
    }

    private var guide: Guide {
        switch axis {
        case .slide:
            return Guide(prepare: ["Stick a piece of tape on the rail, exactly at one edge of the carriage.",
                                   "Make sure the carriage has room to travel and nothing is in its way."],
                         measure: "Measure from the tape to the same edge of the carriage.",
                         positive: "Right", negative: "Left", seconds: 6, percent: 30)
        case .pan:
            return Guide(prepare: ["Stick one piece of tape on the head and one on its base so that they line up.",
                                   "Check that no cable can wind up or pull tight."],
                         measure: "Measure or estimate the angle between the two pieces of tape. A quarter turn is 90°.",
                         positive: "Right", negative: "Left", seconds: 3, percent: 30)
        case .tilt:
            return Guide(prepare: ["Lay a phone flat on the camera with a level app open (iPhone: Measure, Level) and note the angle.",
                                   "Check that the camera can tip without hitting the head or pulling a cable."],
                         measure: "Read the level again. The travel is the difference between the two angles.",
                         positive: "Up", negative: "Down", seconds: 2, percent: 20)
        }
    }

    private var isMoving: Bool { moveTask != nil }
    private var maxPercent: Double { model.rig.device(for: axis)?.maxJogPercent ?? 30 }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("One move that you measure, for a single axis.").foregroundStyle(.secondary)
                Spacer()
                Picker("Axis", selection: $axis) {
                    ForEach(Axis.allCases) { axis in
                        Text(model.uncalibrated.contains(axis) ? axis.title : "\(axis.title) ✓").tag(axis)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 260)
                .disabled(isMoving)
            }
            Text("Moco learns how far the \(axis.rawValue) axis travels per step by making one move that you measure. Directions are as seen from behind the camera.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)

            step(1, "Prepare") {
                ForEach(guide.prepare, id: \.self) { line in
                    Text("• \(line)").fixedSize(horizontal: false, vertical: true)
                }
            }

            step(2, "Move") {
                HStack(spacing: 12) {
                    Stepper("Speed \(Int(percent)) %", value: $percent, in: 10...max(maxPercent, 10), step: 5)
                    Stepper(String(format: "for %.0f s", seconds), value: $seconds, in: 1...20, step: 1)
                    Toggle("Other direction", isOn: $otherDirection)
                }
                .disabled(isMoving)
                HStack {
                    Button(isMoving ? "Moving…" : "Move now") { move(record: true) }
                        .buttonStyle(.borderedProminent)
                        .disabled(isMoving || !model.zeroed || model.isBusy)
                    Button("Stop", role: .destructive) { moveTask?.cancel(); model.stopAll() }
                        .keyboardShortcut(.cancelAction)
                        .disabled(!isMoving)
                    if let sample {
                        Text("The device counted \(abs(sample.steps).formatted()) steps in \(String(format: "%.1f", sample.seconds)) s.")
                            .foregroundStyle(.secondary)
                    }
                }
                Text("Longer moves give a more exact result. Keep a hand near the power switch.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            step(3, "Measure") {
                Text(guide.measure).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    TextField("Travel", text: $travelText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 90)
                        .multilineTextAlignment(.trailing)
                    Text(axis == .slide ? "mm" : "degrees")
                    Picker("It moved", selection: $towardsPositive) {
                        Text(guide.positive).tag(true)
                        Text(guide.negative).tag(false)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 160)
                    Button("Save") { save() }
                        .disabled(sample == nil || travel == nil || isMoving)
                }
                if let saved {
                    Label(saved, systemImage: "checkmark.circle").foregroundStyle(.green)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            HStack {
                Button("Move back") { move(record: false) }
                    .disabled(isMoving || sample == nil || model.isBusy)
                    .help("Repeats the last move in the opposite direction")
                Spacer()
            }
        }
        .onAppear { reset() }
        .onChange(of: axis) { _, _ in reset() }
        .onDisappear { moveTask?.cancel() }
    }

    private func step<Content: View>(_ number: Int, _ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("\(number). \(title)").font(.headline)
            content()
        }
    }

    private var travel: Double? {
        guard let value = Double(travelText.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")),
              value > 0 else { return nil }
        return value
    }

    private func reset() {
        seconds = guide.seconds
        percent = min(guide.percent, maxPercent)
        otherDirection = false
        sample = nil
        travelText = ""
        saved = nil
    }

    /// `record` keeps the move as the one to measure; otherwise it undoes the last one.
    private func move(record: Bool) {
        let direction: Int
        let duration: Double
        let speed: Double
        if record {
            direction = otherDirection ? 2 : 1
            duration = seconds
            speed = percent
        } else {
            guard let sample else { return }
            direction = sample.direction == 1 ? 2 : 1
            duration = sample.seconds
            speed = percent
        }
        let axis = axis
        moveTask = Task {
            let result = await model.calibrationMove(axis, direction: direction, percent: speed, seconds: duration)
            if record, let result {
                sample = result
                saved = nil
            }
            moveTask = nil
        }
    }

    private func save() {
        guard let sample, let travel, model.calibrate(axis, from: sample, travel: travel, towardsPositive: towardsPositive),
              let calibration = model.rig.calibration[axis], let kind = model.rig.device(for: axis)?.kind else { return }
        let unit = axis == .slide ? "mm" : "°"
        saved = String(format: "Saved. 1 %@ is %.0f steps; top speed is about %.1f %@ per second.",
                       unit, abs(calibration.stepsPerUnit), calibration.maxRate(kind), unit)
    }
}
