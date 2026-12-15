import AppKit
import Foundation
import MocoKit

/// The connections to a real Sony camera: Wi-Fi (settings, trigger, record, live view) and the
/// Bluetooth remote (buttons only). While one is open it replaces the simulated camera in the model.
/// Nothing here has run against a camera yet. GAP(cam-transport).
@MainActor
final class SonyController: ObservableObject {
    enum Status: Equatable {
        case off
        case connecting
        case on
        case failed(String)

        var isOn: Bool { self == .on }
        var isBusy: Bool { self == .connecting }
    }

    @Published var host: String { didSet { UserDefaults.standard.set(host, forKey: "sony.host") } }
    @Published var user: String { didSet { UserDefaults.standard.set(user, forKey: "sony.user") } }
    /// Never written to the log. After a successful connection it is kept in a file only this
    /// user can read, outside the project folder (see `CameraLogin`), so it cannot end up in git.
    @Published var password = ""
    @Published private(set) var wifiStatus = Status.off
    /// The Wi-Fi camera while it is connected. The feed takes live view pictures from it.
    @Published private(set) var wifi: SonyPTPCamera?
    @Published private(set) var remoteStatus = Status.off
    @Published private(set) var remoteState = ""
    /// Take pictures and start recording through the Bluetooth remote even when Wi-Fi is connected.
    @Published var triggerOverBluetooth = false { didSet { if oldValue != triggerOverBluetooth { apply() } } }
    @Published private(set) var log: [String] = []

    weak var model: AppModel?
    private var remote: SonyBLERemote?
    private let stamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()

    init() {
        host = UserDefaults.standard.string(forKey: "sony.host") ?? ""
        user = UserDefaults.standard.string(forKey: "sony.user") ?? ""
        password = CameraLogin.password(host: host, user: user) ?? ""
    }

    /// 16 random bytes made once: the camera may remember a paired computer by them.
    private var clientID: Data {
        if let saved = UserDefaults.standard.data(forKey: "sony.clientID"), saved.count == 16 { return saved }
        let fresh = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
        UserDefaults.standard.set(fresh, forKey: "sony.clientID")
        return fresh
    }

    var isActive: Bool { wifiStatus.isOn || remoteStatus.isOn }

    /// One line for the devices panel.
    var summary: String {
        switch (wifiStatus.isOn, remoteStatus.isOn) {
        case (true, true): return "Wi-Fi and Bluetooth"
        case (true, false): return "Wi-Fi"
        case (false, true): return "Bluetooth remote"
        case (false, false): return wifiStatus.isBusy || remoteStatus.isBusy ? "Connecting…" : "Not connected"
        }
    }

    // MARK: Wi-Fi

    func connectWiFi() {
        let address = host.trimmingCharacters(in: .whitespaces)
        guard !address.isEmpty, !wifiStatus.isBusy, wifi == nil else { return }
        let name = user.trimmingCharacters(in: .whitespaces)
        // A login without a password is always refused, and the camera's answer reads like a wrong password.
        if !name.isEmpty, password.isEmpty {
            wifiStatus = .failed("Type the camera's password. It is remembered from the first connection that succeeds.")
            return
        }
        let login = name.isEmpty ? nil : SonyPTPCamera.Login(user: name, password: password)
        let camera = SonyPTPCamera(host: address, login: login, clientID: clientID)
        camera.log = { [weak self] line in self?.note("camera " + line) }
        camera.onDisconnect = { [weak self] reason in
            guard let self else { return }
            self.wifi = nil
            self.wifiStatus = .failed("Connection lost: \(reason)")
            self.apply()
        }
        wifiStatus = .connecting
        note("camera -- connect to \(address) " + (login == nil ? "directly (no user name)" : "through SSH as \(name)"))
        Task {
            do {
                try await camera.connect()
                wifi = camera
                wifiStatus = .on
                if !name.isEmpty { CameraLogin.remember(host: address, user: name, password: password) }
            } catch {
                wifiStatus = .failed(String(describing: error))
            }
            apply()
        }
    }

    func disconnectWiFi() {
        guard let camera = wifi else { return }
        wifi = nil
        wifiStatus = .off
        apply()
        Task { await camera.disconnect() }
    }

    /// Negative nearer, positive farther.
    func focusStep(_ notches: Int) {
        guard let wifi else { return }
        Task {
            do { try await wifi.focusStep(notches) } catch { model?.message = "Focus step failed: \(error)" }
        }
    }

    /// Focus on a point of the picture, 0...1 from the top left.
    func touchFocus(x: Double, y: Double) {
        guard let wifi else { return }
        Task {
            do { try await wifi.touchFocus(x: x, y: y) } catch { model?.message = "Click-to-focus failed: \(error)" }
        }
    }

    // MARK: Bluetooth remote

    func connectRemote() {
        guard remote == nil, !remoteStatus.isBusy else { return }
        let remote = SonyBLERemote()
        remote.log = { [weak self] line in self?.note("camera " + line) }
        remote.onChange = { [weak self] in self?.describeRemote() }
        remote.onDisconnect = { [weak self] reason in
            guard let self else { return }
            self.remote = nil
            self.remoteStatus = .failed("Connection lost: \(reason)")
            self.apply()
        }
        remoteStatus = .connecting
        Task {
            do {
                try await remote.connect()
                self.remote = remote
                remoteStatus = .on
                describeRemote()
            } catch {
                remoteStatus = .failed(String(describing: error))
            }
            apply()
        }
    }

    func disconnectRemote() {
        guard let remote else { return }
        self.remote = nil
        remoteStatus = .off
        remoteState = ""
        apply()
        Task { await remote.disconnect() }
    }

    /// One press and release of a remote button.
    func tap(_ button: SonyRemote.Button) {
        run { remote in
            try await remote.press(button, down: true)
            try await Task.sleep(for: .milliseconds(150))
            try await remote.press(button, down: false)
        }
    }

    func remoteShutter() { run { try await $0.shutter() } }
    func nudge(_ rocker: SonyRemote.Rocker) { run { try await $0.nudge(rocker) } }

    private func run(_ action: @escaping (SonyBLERemote) async throws -> Void) {
        guard let remote else { return }
        Task {
            do { try await action(remote) } catch { model?.message = "Bluetooth remote: \(error)" }
        }
    }

    private func describeRemote() {
        guard let remote else { return }
        func text(_ value: Bool?, _ yes: String, _ no: String) -> String { value.map { $0 ? yes : no } ?? "–" }
        remoteState = "Focus \(text(remote.focusAcquired, "locked", "not locked"))   Shutter \(text(remote.shutterActive, "open", "idle"))"
            + "   \(text(remote.isRecording, "Recording", "Not recording"))"
    }

    // MARK: shared

    /// Which connection a picture or a record press goes through right now.
    var triggerRoute: String {
        remote != nil && (wifi == nil || triggerOverBluetooth) ? "Bluetooth" : "Wi-Fi"
    }

    /// Takes one picture through the active connection, for trying it out without a timelapse.
    func takePicture() {
        guard let model, isActive else { return }
        Task {
            do { try await model.camera.trigger() } catch { model.message = "Couldn't take a picture: \(error)" }
        }
    }

    func toggleRecording() {
        guard let model, isActive else { return }
        Task {
            do { try await model.camera.setRecording(!model.camera.isRecording) } catch {
                model.message = "Couldn't change recording: \(error)"
            }
        }
    }

    /// Gives the model the camera that matches the open connections, or the simulated one back.
    private func apply() {
        let camera: Camera?
        if let remote, wifi == nil || triggerOverBluetooth {
            camera = RemoteTriggerCamera(remote: remote, settings: wifi)
        } else {
            camera = wifi
        }
        model?.useCamera(camera)
    }

    private func note(_ line: String) {
        log.append(stamp.string(from: Date()) + " " + line)
        if log.count > 1500 { log.removeFirst(500) }
        model?.appendLog(line)
    }

    func copyLog() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(log.joined(separator: "\n"), forType: .string)
    }
}
