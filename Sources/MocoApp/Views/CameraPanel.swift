import MocoKit
import SwiftUI

struct CameraPanel: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 9) {
                PanelTitle("Camera")
                ForEach(CameraSetting.allCases) { setting in
                    SettingRow(setting: setting)
                }
                Toggle("Lock white balance", isOn: Binding(get: { model.whiteBalanceLocked },
                                                           set: { model.lockWhiteBalance($0) }))
                    .help("Reads the current white balance and fixes it as a Kelvin value")
                if !model.camera.focusIsAbsolute {
                    Text("This camera reports no focus position, so focus keyframes are approximate.")
                        .font(.caption).foregroundStyle(.orange)
                }

                PanelTitle("Shot").padding(.top, 8)
                Picker("Mode", selection: shotBinding(\.mode)) {
                    Text("Video").tag(Shot.Mode.video)
                    Text("Timelapse").tag(Shot.Mode.timelapse)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                numberRow("Duration", value: shotBinding(\.duration), range: 1...3600, step: 1, unit: "s")
                if model.shot.mode == .timelapse {
                    numberRow("Interval", value: shotBinding(\.interval), range: 0.5...3600, step: 0.5, unit: "s")
                    numberRow("Frames", value: Binding(get: { Double(model.shot.frameCount) },
                                                      set: { count in model.edit { $0.frameCount = Int(count) } }),
                              range: 2...10000, step: 10, unit: "")
                    numberRow("Settle", value: shotBinding(\.settle), range: 0...10, step: 0.1, unit: "s")
                    Text(timelapseSummary).font(.caption).foregroundStyle(.secondary)
                    if model.framesTaken > 0 {
                        Text("\(model.framesTaken) frames taken").font(.caption).foregroundStyle(.secondary)
                    }
                }

                PanelTitle("Playback").padding(.top, 8)
                Picker("Motion", selection: $model.strategy) {
                    Text("Free curves").tag(Player.Strategy.streamedSpeed)
                    Text("Firmware points").tag(Player.Strategy.firmwarePoints)
                }
                .labelsHidden()
                Text(model.strategy == .streamedSpeed
                     ? "The app steers each axis along its curve. Unconfirmed on the real slider."
                     : "The slider runs straight moves between up to six stored points.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
        }
        .disabled(model.isBusy)
    }

    private func shotBinding<Value>(_ keyPath: WritableKeyPath<Shot, Value>) -> Binding<Value> {
        Binding(get: { model.shot[keyPath: keyPath] },
                set: { value in model.edit { $0[keyPath: keyPath] = value } })
    }

    private func numberRow(_ title: String, value: Binding<Double>, range: ClosedRange<Double>,
                           step: Double, unit: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            TextField(title, value: value, format: .number.precision(.fractionLength(0...1)))
                .textFieldStyle(.roundedBorder)
                .frame(width: 70)
                .multilineTextAlignment(.trailing)
                .labelsHidden()
            Text(unit).foregroundStyle(.secondary).frame(width: 12, alignment: .leading)
            Stepper(title, value: value, in: range, step: step).labelsHidden()
        }
    }

    private var timelapseSummary: String {
        let shooting = Double(model.shot.frameCount) * model.shot.interval
        let minutes = Int(shooting / 60)
        return "Shooting time about \(minutes) min \(Int(shooting) % 60) s. Clip length \(String(format: "%.1f", Double(model.shot.frameCount) / 25)) s at 25 fps."
    }
}

/// One camera setting: value control, readout and keyframe button.
struct SettingRow: View {
    @EnvironmentObject var model: AppModel
    let setting: CameraSetting

    var body: some View {
        let capability = model.camera.capability(setting)
        let value = model.cameraValues[setting] ?? 0
        let locked = setting == .whiteBalance && model.whiteBalanceLocked
        HStack(spacing: 6) {
            Circle().fill(TrackTarget.camera(setting).color).frame(width: 8, height: 8)
            Text(setting.title)
            Spacer()
            if let values = capability.values {
                Button { step(values, from: value, by: -1) } label: { Image(systemName: "chevron.left") }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Lower \(setting.title)")
                Text(setting.format(value)).monospacedDigit().frame(width: 62)
                Button { step(values, from: value, by: 1) } label: { Image(systemName: "chevron.right") }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Raise \(setting.title)")
            } else {
                Slider(value: Binding(get: { value }, set: { model.setCamera(setting, to: $0) }), in: capability.range)
                    .frame(width: 80)
                Text(setting.format(value)).monospacedDigit().frame(width: 62, alignment: .trailing)
            }
            KeyButton(target: .camera(setting))
        }
        .disabled(capability.unavailableReason != nil || locked)
        .help(capability.unavailableReason ?? (locked ? "White balance is locked" : ""))
    }

    private func step(_ values: [Double], from value: Double, by offset: Int) {
        let sorted = values.sorted()
        let index = sorted.enumerated().min { abs($0.element - value) < abs($1.element - value) }?.offset ?? 0
        let next = min(max(index + offset, 0), sorted.count - 1)
        model.setCamera(setting, to: sorted[next])
    }
}
