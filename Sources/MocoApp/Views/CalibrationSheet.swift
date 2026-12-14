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

/// Walks the user through measuring one axis: mark, move, measure, save.
struct CalibrationSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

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
                Text("Calibrate").font(.title3.bold())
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

            if !model.zeroed {
                Label("Set the zero point first (Devices, Set zero here). Without it the rig does not count steps.",
                      systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }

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
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction).disabled(isMoving)
            }
        }
        .padding(20)
        .frame(width: 560)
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
