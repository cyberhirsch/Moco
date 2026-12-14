import MocoKit
import SwiftUI

/// Row in the devices panel that opens the Sony camera connections.
struct SonyCameraSection: View {
    @EnvironmentObject var model: AppModel
    @State private var showing = false

    var body: some View {
        SonyCameraRow(sony: model.sony, showing: $showing)
    }
}

private struct SonyCameraRow: View {
    @ObservedObject var sony: SonyController
    @Binding var showing: Bool

    var body: some View {
        HStack {
            Circle().fill(sony.isActive ? Color.green : Color.gray).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 0) {
                Text("Sony camera")
                Text(sony.summary).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Set up…") { showing = true }
                .controlSize(.small)
                .popover(isPresented: $showing, arrowEdge: .trailing) {
                    SonyCameraSetup(sony: sony)
                }
        }
    }
}

/// Wi-Fi and Bluetooth connection to a Sony camera, with the log of what was said.
struct SonyCameraSetup: View {
    @ObservedObject var sony: SonyController

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            wifi
            Divider()
            bluetooth
            if sony.isActive {
                Divider()
                HStack(spacing: 6) {
                    Text("Try it").font(.headline)
                    Button("Take picture") { sony.takePicture() }
                    Button("Start or stop recording") { sony.toggleRecording() }
                    Text("through \(sony.triggerRoute)").font(.caption).foregroundStyle(.secondary)
                }
                .controlSize(.small)
            }
            Divider()
            logView
        }
        .padding(14)
        .frame(width: 420)
    }

    // MARK: Wi-Fi

    private var wifi: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Wi-Fi").font(.headline)
            Text("Sets shutter, aperture, ISO and white balance, takes pictures, records, and delivers a live picture. Works on an A7C II; other bodies are untried.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Group {
                TextField("Camera address, for example 192.168.1.20", text: $sony.host)
                TextField("User name (only with Access Authen. on)", text: $sony.user)
                SecureField("Password (remembered after connecting)", text: $sony.password)
            }
            .textFieldStyle(.roundedBorder)
            .disabled(sony.wifiStatus.isOn || sony.wifiStatus.isBusy)
            HStack {
                if sony.wifiStatus.isOn {
                    Button("Disconnect") { sony.disconnectWiFi() }
                } else {
                    Button("Connect") { sony.connectWiFi() }
                        .disabled(sony.host.trimmingCharacters(in: .whitespaces).isEmpty || sony.wifiStatus.isBusy)
                }
                statusText(sony.wifiStatus, on: sony.wifi?.name ?? "Connected")
            }
            if sony.wifiStatus.isOn {
                HStack(spacing: 6) {
                    Text("Focus").foregroundStyle(.secondary)
                    focusButton(-7, "chevron.left.to.line", "Focus much nearer")
                    focusButton(-3, "chevron.left.2", "Focus nearer")
                    focusButton(-1, "chevron.left", "Focus a little nearer")
                    focusButton(1, "chevron.right", "Focus a little farther")
                    focusButton(3, "chevron.right.2", "Focus farther")
                    focusButton(7, "chevron.right.to.line", "Focus much farther")
                    Text("hold to keep moving; needs MF").font(.caption).foregroundStyle(.secondary)
                }
                .controlSize(.small)
            }
        }
    }

    /// One focus step per click; held down, the step repeats.
    private func focusButton(_ notches: Int, _ symbol: String, _ label: String) -> some View {
        Button { sony.focusStep(notches) } label: { Image(systemName: symbol) }
            .buttonRepeatBehavior(.enabled)
            .accessibilityLabel(label)
            .help(label)
    }

    // MARK: Bluetooth

    private var bluetooth: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Bluetooth remote").font(.headline)
            Text("Presses buttons only: shutter, record, AF-ON, focus and zoom. It cannot set shutter, aperture, ISO or white balance and has no picture. Pairing with a Mac is not confirmed yet.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                if sony.remoteStatus.isOn {
                    Button("Disconnect") { sony.disconnectRemote() }
                } else {
                    Button("Connect") { sony.connectRemote() }.disabled(sony.remoteStatus.isBusy)
                }
                statusText(sony.remoteStatus, on: "Connected")
            }
            if sony.remoteStatus.isOn {
                HStack(spacing: 6) {
                    Button("Half press") { sony.tap(.halfPress) }
                    Button("Shutter") { sony.remoteShutter() }
                    Button("Record") { sony.tap(.record) }
                    Button("AF-ON") { sony.tap(.afOn) }
                }
                HStack(spacing: 6) {
                    Button("Focus near") { sony.nudge(.focusNear) }
                    Button("Focus far") { sony.nudge(.focusFar) }
                    Button("Zoom in") { sony.nudge(.zoomIn) }
                    Button("Zoom out") { sony.nudge(.zoomOut) }
                }
                Text(sony.remoteState).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                Toggle("Take pictures and record through Bluetooth", isOn: $sony.triggerOverBluetooth)
                    .disabled(!sony.wifiStatus.isOn)
                    .help("Without Wi-Fi the Bluetooth remote is used anyway")
            }
        }
        .controlSize(.small)
    }

    // MARK: log

    private var logView: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Log").font(.headline)
                Spacer()
                Button("Copy log") { sony.copyLog() }.controlSize(.small).disabled(sony.log.isEmpty)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(Array(sony.log.suffix(300).enumerated()), id: \.offset) { index, line in
                            Text(line)
                                .font(.system(size: 10, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id(index)
                        }
                    }
                }
                .frame(height: 150)
                .background(Color.black.opacity(0.06))
                .onChange(of: sony.log.count) { _, _ in
                    proxy.scrollTo(min(sony.log.count, 300) - 1, anchor: .bottom)
                }
            }
        }
    }

    private func statusText(_ status: SonyController.Status, on: String) -> some View {
        Group {
            switch status {
            case .off: Text("Not connected").foregroundStyle(.secondary)
            case .connecting: Text("Connecting…").foregroundStyle(.secondary)
            case .on: Text(on).foregroundStyle(.green)
            case .failed(let reason): Text(reason).foregroundStyle(.orange)
            }
        }
        .font(.caption)
        .fixedSize(horizontal: false, vertical: true)
    }
}
