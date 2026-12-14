import MocoKit
import SwiftUI

struct DevicesPanel: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            PanelTitle("Devices")
            ForEach(model.devices) { device in
                deviceRow(device.title, open: model.deviceOpen[device.kind] ?? false, detail: battery(device.kind),
                          action: { toggle(device.kind) }, remove: { model.remove(device) })
            }
            if model.camera is SimCamera {
                deviceRow("No camera", open: false, detail: "", action: nil)
            } else {
                deviceRow(model.camera.name, open: model.cameraConnected, detail: model.isRecording ? "REC" : "", action: nil)
            }
            if model.deviceOpen[.slider] == true, model.deviceOpen[.pons] == true, !model.linked {
                Text("Slider and head are not linked.").font(.caption).foregroundStyle(.orange)
            }

            Menu("Add device") {
                ForEach(DeviceChoice.allCases) { device in
                    Button(device.menuTitle) { model.add(device) }
                        .disabled(model.devices.contains(device))
                }
            }
            .controlSize(.small)
            .fixedSize()
            .disabled(model.isBusy)
            .help("Adds a device to the list and connects to it. A second slider or head replaces the first.")

            if model.usesRealRig, model.deviceOpen.values.contains(true) {
                RigSetupSection()
            }

            PanelTitle("Jog").padding(.top, 6)
            HStack(alignment: .center, spacing: 14) {
                VStack(spacing: 4) {
                    JogPad { x, y in
                        model.jogDemand[.pan] = x
                        model.jogDemand[.tilt] = y
                    }
                    Text("Pan and tilt").font(.caption).foregroundStyle(.secondary)
                }
                VStack(spacing: 4) {
                    JogStrip { x in model.jogDemand[.slide] = x }
                    Text("Slide").font(.caption).foregroundStyle(.secondary)
                }
            }
            .disabled(model.isBusy)
            .opacity(model.isBusy ? 0.4 : 1)

            PanelTitle("Position").padding(.top, 6)
            ForEach(Axis.allCases) { axis in
                VStack(alignment: .leading, spacing: 1) {
                    HStack {
                        Circle().fill(TrackTarget.axis(axis).color).frame(width: 8, height: 8)
                        Text(axis.title)
                        Spacer()
                        Text(model.format(.axis(axis), model.positions[axis] ?? 0))
                            .monospacedDigit()
                            .foregroundStyle(model.measured[axis] == true ? Color.primary : Color.secondary)
                            .help(model.measured[axis] == true ? "Measured" : "Estimated while moving")
                        KeyButton(target: .axis(axis))
                    }
                    StepReadout(axis: axis).padding(.leading, 16)
                }
            }
            Spacer()
        }
        .padding(12)
    }

    private func battery(_ kind: DeviceKind) -> String {
        model.battery[kind].map { "\($0)%" } ?? ""
    }

    private func toggle(_ kind: DeviceKind) {
        if model.deviceOpen[kind] == true { model.disconnect(kind) } else { model.reconnect() }
    }

    private func deviceRow(_ name: String, open: Bool, detail: String, action: (() -> Void)?,
                           remove: (() -> Void)? = nil) -> some View {
        HStack {
            Circle().fill(open ? Color.green : Color.gray).frame(width: 8, height: 8)
            Text(name)
            Spacer()
            Text(detail).monospacedDigit().foregroundStyle(.secondary)
            if let action {
                Button(open ? "Disconnect" : "Connect", action: action).controlSize(.small)
            }
            if let remove {
                Button(action: remove) { Image(systemName: "minus.circle") }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Remove \(name) from the list")
                    .accessibilityLabel("Remove \(name)")
                    .disabled(model.isBusy)
            }
        }
    }
}

/// Two-axis jog control. Reports -1...1 for x (right positive) and y (up positive); 0, 0 on release.
struct JogPad: View {
    let onChange: (Double, Double) -> Void
    @State private var knob: CGSize = .zero
    private let size: CGFloat = 96

    var body: some View {
        ZStack {
            Circle().stroke(Color.secondary.opacity(0.5), lineWidth: 1)
            Circle().fill(Color.secondary.opacity(0.6)).frame(width: 28, height: 28).offset(knob)
        }
        .frame(width: size, height: size)
        .contentShape(Circle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { gesture in
                    let radius = size / 2
                    var dx = gesture.location.x - radius
                    var dy = gesture.location.y - radius
                    let length = max(hypot(dx, dy), 0.001)
                    if length > radius {
                        dx *= radius / length
                        dy *= radius / length
                    }
                    knob = CGSize(width: dx, height: dy)
                    onChange(Double(dx / radius), Double(-dy / radius))
                }
                .onEnded { _ in
                    knob = .zero
                    onChange(0, 0)
                }
        )
        .accessibilityLabel("Pan and tilt jog")
    }
}

/// One-axis jog control that springs back to the centre.
struct JogStrip: View {
    let onChange: (Double) -> Void
    @State private var knob: CGFloat = 0
    private let width: CGFloat = 96

    var body: some View {
        ZStack {
            Capsule().stroke(Color.secondary.opacity(0.5), lineWidth: 1)
            Circle().fill(Color.secondary.opacity(0.6)).frame(width: 24, height: 24).offset(x: knob)
        }
        .frame(width: width, height: 30)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { gesture in
                    let half = width / 2 - 12
                    knob = min(max(gesture.location.x - width / 2, -half), half)
                    onChange(Double(knob / half))
                }
                .onEnded { _ in
                    knob = 0
                    onChange(0)
                }
        )
        .accessibilityLabel("Slide jog")
    }
}

/// The device's raw step count for one axis, for debugging and calibration.
struct StepReadout: View {
    @EnvironmentObject var model: AppModel
    let axis: Axis

    var body: some View {
        Group {
            if let steps = model.steps[axis] {
                Text("\(steps.formatted()) steps")
            } else {
                Text("not counting").foregroundStyle(.orange)
            }
        }
        .font(.caption2)
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .help("The device's own step count, updated each time the axis stops. \"Not counting\" means it has no zero point.")
    }
}
