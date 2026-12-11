import MocoKit
import SwiftUI

struct MainView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            ToolbarRow()
            Divider()
            HStack(spacing: 0) {
                DevicesPanel().frame(width: 240)
                Divider()
                FeedPanel().frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                CameraPanel().frame(width: 300)
            }
            Divider()
            TimelinePanel().frame(height: 300)
        }
        .alert("Moco", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
            Button("OK") { model.message = nil }
        } message: {
            Text(model.message ?? "")
        }
    }
}

struct ToolbarRow: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        HStack(spacing: 10) {
            TextField("Shot name", text: Binding(get: { model.shot.name }, set: { name in model.edit { $0.name = name } }))
                .textFieldStyle(.plain)
                .font(.headline)
                .frame(maxWidth: 220)
            Picker("Rig", selection: Binding(get: { model.rigKind }, set: { model.use($0) })) {
                ForEach(AppModel.RigKind.allCases) { kind in
                    Text(kind.rawValue).tag(kind)
                }
            }
            .labelsHidden()
            .frame(width: 210)
            .disabled(model.isBusy)
            Spacer()
            Text(stateText).foregroundStyle(.secondary).monospacedDigit()
            Button { model.backToStart() } label: { Label("Back to start", systemImage: "backward.end") }
                .disabled(model.isBusy)
            Button { model.preview() } label: { Label("Preview", systemImage: "play") }
                .disabled(model.isBusy)
            Button { model.runAndRecord() } label: {
                Label(model.shot.mode == .video ? "Run and record" : "Run timelapse", systemImage: "record.circle")
            }
            .disabled(model.isBusy)
            Button(role: .destructive) { model.stopAll() } label: { Label("Stop all", systemImage: "hand.raised") }
                .keyboardShortcut(.cancelAction)
                .help("Stops every axis, the run and the recording (Esc)")
        }
        .labelStyle(.titleAndIcon)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var stateText: String {
        switch model.playerState {
        case .idle: return ""
        case .movingToStart: return "Moving to position…"
        case .running: return String(format: "Running %.1f s of %.1f s", model.playhead, model.shot.duration)
        case .timelapse(let frame, let count): return "Frame \(frame) of \(count)"
        case .failed: return "Stopped"
        }
    }
}

/// Diamond that adds or removes a keyframe at the playhead for one track.
struct KeyButton: View {
    @EnvironmentObject var model: AppModel
    let target: TrackTarget

    var body: some View {
        let on = model.hasKey(target)
        Button { model.toggleKey(target) } label: {
            Image(systemName: on ? "diamond.fill" : "diamond")
                .foregroundStyle(on ? Color.orange : Color.secondary)
        }
        .buttonStyle(.plain)
        .help(on ? "Remove the keyframe at the playhead" : "Add a keyframe at the playhead")
        .accessibilityLabel(on ? "Remove \(target.title) keyframe" : "Add \(target.title) keyframe")
    }
}

extension TrackTarget {
    var color: Color {
        switch self {
        case .axis(.slide): return .blue
        case .axis(.pan): return .teal
        case .axis(.tilt): return .orange
        case .camera(.focus): return .yellow
        case .camera(.aperture): return .purple
        case .camera(.shutter): return .pink
        case .camera(.iso): return .green
        case .camera(.whiteBalance): return .cyan
        }
    }
}

struct PanelTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
    }
}
