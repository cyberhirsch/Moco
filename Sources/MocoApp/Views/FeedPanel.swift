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
                }
                HStack {
                    // A USB picture source cannot read the camera's settings, so the values stay hidden there.
                    if feed.activeID == nil || feed.activeID == CameraFeed.networkID {
                        Text(hud).font(.caption).monospacedDigit().foregroundStyle(.white)
                    }
                    Spacer()
                    if model.isRecording {
                        Label("REC", systemImage: "record.circle.fill").font(.caption).foregroundStyle(.red)
                    }
                    Text(feed.activeName ?? "Test scene").font(.caption).foregroundStyle(.white.opacity(0.7))
                }
                .padding(8)
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))

            HStack(spacing: 12) {
                Picker("Picture", selection: Binding(get: { feed.activeID }, set: { feed.select($0) })) {
                    Text("Test scene").tag(String?.none)
                    ForEach(feed.sources) { source in
                        Text(source.name).tag(String?.some(source.id))
                    }
                }
                .frame(width: 230)
                Button("Save frame", action: saveFrame)
                    .keyboardShortcut("s", modifiers: .command)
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
        if feed.activeID != nil {
            // Keep the last picture until the camera delivers its first frame.
            if let image = feed.currentImage() { renderer.show(image, peaking: peaking) }
            return
        }
        func unit(_ axis: Axis) -> Double {
            let range = model.range(.axis(axis))
            let span = range.upperBound - range.lowerBound
            return span > 0 ? ((model.positions[axis] ?? 0) - range.lowerBound) / span : 0.5
        }
        renderer.render(slide: unit(.slide), pan: unit(.pan) * 2 - 1, tilt: unit(.tilt) * 2 - 1,
                        focus: model.cameraValues[.focus] ?? 0.5, peaking: peaking)
    }
}
