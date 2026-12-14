import MocoKit
import SwiftUI

struct FeedPanel: View {
    @EnvironmentObject var model: AppModel
    @StateObject private var renderer = FeedRenderer()
    @StateObject private var feed = CameraFeed()
    @State private var peaking = PeakingSettings()
    @State private var savedNote: String?
    private let clock = Timer.publish(every: 1.0 / 15, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 8) {
            ZStack(alignment: .topLeading) {
                Color.black
                if let frame = renderer.frame {
                    Image(decorative: frame, scale: 1)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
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
                Text("Focus").foregroundStyle(.secondary)
                Slider(value: Binding(get: { model.cameraValues[.focus] ?? 0.5 },
                                      set: { model.setCamera(.focus, to: $0) }), in: 0...1)
                    .frame(width: 150)
                    .disabled(model.isBusy || model.camera.capability(.focus).unavailableReason != nil)
                    .help(model.camera.capability(.focus).unavailableReason ?? "")
                KeyButton(target: .camera(.focus))
            }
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
