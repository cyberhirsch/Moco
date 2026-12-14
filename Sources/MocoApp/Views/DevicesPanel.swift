import MocoKit
import SwiftUI

struct DevicesPanel: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            PanelTitle("Devices")
            deviceRow("AXIS slider", open: model.deviceOpen[.slider] ?? false, detail: battery(.slider)) {
                toggle(.slider)
            }
            deviceRow("PONS head", open: model.deviceOpen[.pons] ?? false, detail: battery(.pons)) {
                toggle(.pons)
            }
            deviceRow(model.camera.name, open: model.cameraConnected, detail: model.isRecording ? "REC" : "", action: nil)
            if model.deviceOpen[.slider] == true, model.deviceOpen[.pons] == true, !model.linked {
                Text("Slider and head are not linked.").font(.caption).foregroundStyle(.orange)
            }

            if model.rigKind == .bluetooth, model.deviceOpen.values.contains(true) {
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

    private func deviceRow(_ name: String, open: Bool, detail: String, action: (() -> Void)?) -> some View {
        HStack {
            Circle().fill(open ? Color.green : Color.gray).frame(width: 8, height: 8)
            Text(name)
            Spacer()
            Text(detail).monospacedDigit().foregroundStyle(.secondary)
            if let action {
                Button(open ? "Disconnect" : "Connect", action: action).controlSize(.small)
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
