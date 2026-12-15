import MocoKit
import SwiftUI

struct FeedPanel: View {
    @EnvironmentObject var model: AppModel
    @StateObject private var renderer = FeedRenderer()
    @StateObject private var feed = CameraFeed()
    @State private var peaking = PeakingSettings()
    @State private var savedNote: String?
    /// Where the picture was last clicked for focus, shown briefly.
    @State private var touched: UnitPoint?
    private let clock = Timer.publish(every: 1.0 / 15, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 8) {
            ZStack(alignment: .topLeading) {
                Color.black
                if let frame = renderer.frame {
                    Image(decorative: frame, scale: 1)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .overlay {
                            // A click on the picture asks the camera to focus there, as a touch on its own screen would.
                            GeometryReader { area in
                                ZStack(alignment: .topLeading) {
                                    Color.clear.contentShape(Rectangle())
                                        .onTapGesture(coordinateSpace: .local) { at in
                                            guard model.sony.wifi != nil, area.size.width > 0, area.size.height > 0 else { return }
                                            let point = UnitPoint(x: at.x / area.size.width, y: at.y / area.size.height)
                                            model.sony.touchFocus(x: point.x, y: point.y)
                                            touched = point
                                            let mark = point
                                            Task {
                                                try? await Task.sleep(for: .seconds(1.5))
                                                if touched == mark { touched = nil }
                                            }
                                        }
                                    if let touched {
                                        RoundedRectangle(cornerRadius: 3).stroke(.yellow, lineWidth: 1.5)
                                            .frame(width: 44, height: 44)
                                            .offset(x: touched.x * area.size.width - 22, y: touched.y * area.size.height - 22)
                                            .allowsHitTesting(false)
                                    }
                                }
                            }
                        }
                        .help(model.sony.wifi == nil ? "" : "Click to focus there (the camera must be in autofocus)")
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "video.slash").font(.system(size: 44, weight: .light))
                        Text("No signal").font(.title3)
                        Text(feed.activeID == nil ? "Choose a camera under Picture." : "Waiting for the camera's picture…")
                            .font(.caption)
                    }
                    .foregroundStyle(.white.opacity(0.55))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityElement(children: .combine)
                }
                HStack {
                    // Only the network link reads the camera's settings; a USB picture source cannot.
                    if feed.activeID == CameraFeed.networkID {
                        Text(hud).font(.caption).monospacedDigit().foregroundStyle(.white)
                    }
                    Spacer()
                    if model.isRecording {
                        Label("REC", systemImage: "record.circle.fill").font(.caption).foregroundStyle(.red)
                    }
                    if let name = feed.activeName {
                        Text(name).font(.caption).foregroundStyle(.white.opacity(0.7))
                    }
                }
                .padding(8)
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))

            HStack(spacing: 12) {
                Picker("Picture", selection: Binding(get: { feed.activeID }, set: { feed.select($0) })) {
                    Text("None").tag(String?.none)
                    ForEach(feed.sources) { source in
                        Text(source.name).tag(String?.some(source.id))
                    }
                }
                .frame(width: 230)
                Button("Save frame", action: saveFrame)
                    .keyboardShortcut("s", modifiers: [.command, .option])
                    .disabled(feed.activeID == nil)
                    .help("Saves the current camera picture to Pictures/Moco")
                if let savedNote {
                    Text(savedNote).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
            }

            HStack(spacing: 12) {
                Toggle("Focus peaking", isOn: $peaking.enabled)
                Picker("Colour", selection: $peaking.tint) {
                    ForEach(PeakingSettings.Tint.allCases) { tint in
                        Text(tint.rawValue.capitalized).tag(tint)
                    }
                }
                .frame(width: 130)
                .disabled(!peaking.enabled)
                Text("Threshold").foregroundStyle(.secondary)
                Slider(value: $peaking.threshold, in: 0.05...0.9).frame(width: 90).disabled(!peaking.enabled)
                Spacer()
            }

            FocusRow()
        }
        .padding(12)
        .onReceive(clock) { _ in draw() }
        .onAppear { draw() }
        .onReceive(model.sony.$wifi) { camera in
            // A camera connected over Wi-Fi becomes one more picture source.
            feed.setNetworkSource(name: camera.map { "\($0.name) over Wi-Fi" },
                                  fetch: camera.map { camera in { try? await camera.liveViewFrame() } })
        }
        .onChange(of: feed.problem) { _, problem in
            if let problem {
                model.message = problem
                feed.problem = nil
            }
        }
    }

    private var hud: String {
        [CameraSetting.shutter, .aperture, .iso, .whiteBalance]
            .map { $0.format(model.cameraValues[$0] ?? 0) }
            .joined(separator: "   ")
    }

    private func saveFrame() {
        do {
            savedNote = "Saved \(try feed.saveFrame().lastPathComponent)"
        } catch {
            model.message = "Couldn't save the frame: \(error)"
        }
    }

    private func draw() {
        guard feed.activeID != nil else {
            renderer.clear()
            return
        }
        // Keep the last picture until the camera delivers its next frame.
        if let image = feed.currentImage() { renderer.show(image, peaking: peaking) }
    }
}


/// Focus as a wide slider. The thumb moves freely while dragged; the camera is asked only on release.
private struct FocusRow: View {
    @EnvironmentObject private var model: AppModel
    /// Where the thumb is while dragged, and afterwards until the camera has caught up.
    @State private var wanted: Double?
    @State private var dragging = false
    @State private var released = Date.distantPast

    private var actual: Double { model.cameraValues[.focus] ?? 0.5 }
    private var reason: String? { model.camera.capability(.focus).unavailableReason }

    var body: some View {
        HStack(spacing: 12) {
            Text("Focus").foregroundStyle(.secondary)
            Text("near").font(.caption).foregroundStyle(.tertiary)
            Slider(value: Binding(get: { wanted ?? actual }, set: { wanted = $0 }), in: 0...1) { editing in
                dragging = editing
                guard !editing, let wanted else { return }
                released = Date()
                model.setCamera(.focus, to: wanted)
            }
            .controlSize(.large)
            .disabled(model.isBusy || reason != nil)
            .help(reason ?? "Drag to where focus should go; the camera moves when you let go")
            Text("far").font(.caption).foregroundStyle(.tertiary)
            Text(label).monospacedDigit().frame(width: 76, alignment: .trailing)
                .foregroundStyle(wanted == nil ? .primary : .secondary)
            KeyButton(target: .camera(.focus))
        }
        .onChange(of: actual) { _, now in
            // Hand the thumb back to the camera's own reading once it has arrived, or after a while.
            guard !dragging, let wanted else { return }
            if abs(now - wanted) <= 0.015 || Date().timeIntervalSince(released) > 6 { self.wanted = nil }
        }
    }

    private var label: String {
        let now = Int((actual * 100).rounded())
        guard let wanted else { return "\(now)" }
        return "\(now) → \(Int((wanted * 100).rounded()))"
    }
}
