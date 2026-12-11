import MocoKit
import SwiftUI

struct TimelinePanel: View {
    @EnvironmentObject var model: AppModel
    @State private var zoom: Double = 1

    var body: some View {
        HStack(spacing: 0) {
            trackList.frame(width: 240)
            Divider()
            VStack(spacing: 0) {
                header
                GeometryReader { geometry in
                    ScrollView(.horizontal) {
                        CurveEditor()
                            .frame(width: max(geometry.size.width, geometry.size.width * zoom), height: geometry.size.height)
                    }
                }
            }
        }
    }

    private var trackList: some View {
        VStack(alignment: .leading, spacing: 2) {
            PanelTitle("Tracks").padding(.bottom, 4)
            ForEach(TrackTarget.all) { target in
                let track = model.shot.track(target)
                HStack(spacing: 6) {
                    Circle().fill(target.color).frame(width: 8, height: 8)
                    Text(target.title).foregroundStyle(track == nil ? Color.secondary : Color.primary)
                    Spacer()
                    if let value = track?.value(at: model.playhead) {
                        Text(model.format(target, value)).monospacedDigit().foregroundStyle(.secondary)
                    }
                    KeyButton(target: target)
                }
                .padding(.vertical, 3)
                .padding(.horizontal, 6)
                .background(model.selection == target ? Color.accentColor.opacity(0.18) : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
                .onTapGesture {
                    model.selection = target
                    model.selectedKey = nil
                }
            }
            Spacer()
        }
        .padding(10)
    }

    private var selectedKeyframe: Keyframe? {
        guard let id = model.selectedKey else { return nil }
        return model.shot.track(model.selection)?.keyframes.first { $0.id == id }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text(model.selection.title).font(.caption).foregroundStyle(model.selection.color)
            if let key = selectedKeyframe, !model.selection.isStepped {
                Picker("Curve", selection: Binding(get: { key.interpolation }, set: { setInterpolation(key, $0) })) {
                    Text("Linear").tag(Interpolation.linear)
                    Text("Ease").tag(Interpolation.ease)
                    Text("Bezier").tag(Interpolation.bezier)
                    Text("Hold").tag(Interpolation.hold)
                }
                .frame(width: 150)
            }
            if selectedKeyframe != nil {
                Button("Delete keyframe") { deleteSelected() }
                    .keyboardShortcut(.delete, modifiers: [])
            }
            Spacer()
            Toggle("Snap", isOn: $model.snap).toggleStyle(.checkbox)
            Text("Zoom").foregroundStyle(.secondary)
            Slider(value: $zoom, in: 1...8).frame(width: 100)
            Text(String(format: "%.2f s of %.0f s", model.playhead, model.shot.duration))
                .monospacedDigit().foregroundStyle(.secondary).frame(width: 110, alignment: .trailing)
        }
        .font(.caption)
        .controlSize(.small)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
    }

    private func setInterpolation(_ key: Keyframe, _ interpolation: Interpolation) {
        let target = model.selection
        guard let track = model.shot.track(target), let index = track.keyframes.firstIndex(where: { $0.id == key.id }) else { return }
        let next = index + 1 < track.keyframes.count ? track.keyframes[index + 1] : nil
        model.edit { shot in
            shot.edit(target) { track in
                track.update(key.id) { changed in
                    changed.interpolation = interpolation
                    if interpolation == .bezier, changed.outgoing.dt == 0, let next {
                        changed.outgoing = .init(dt: (next.time - changed.time) / 3, dv: 0)
                    }
                }
                if interpolation == .bezier, let next, next.incoming.dt == 0 {
                    track.update(next.id) { $0.incoming = .init(dt: -(next.time - key.time) / 3, dv: 0) }
                }
            }
        }
    }

    private func deleteSelected() {
        guard let id = model.selectedKey else { return }
        let target = model.selection
        model.edit { shot in shot.edit(target) { track in track.removeKey(id) } }
        model.selectedKey = nil
    }
}

/// Curves of all tracks over time. The selected track is editable:
/// drag a keyframe to move it, drag a bezier handle to shape the curve,
/// Option-click to add a keyframe, drag anywhere else to move the playhead.
struct CurveEditor: View {
    @EnvironmentObject var model: AppModel
    @State private var drag: DragKind?

    private enum DragKind: Equatable {
        case key(Keyframe.ID)
        case outgoing(Keyframe.ID)
        case incoming(Keyframe.ID)
        case scrub
    }

    private let inset: CGFloat = 14

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            Canvas { context, _ in
                draw(in: &context, size: size)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in dragChanged(gesture, size: size) }
                    .onEnded { _ in dragEnded() }
            )
        }
        .background(Color(nsColor: .textBackgroundColor).opacity(0.4))
    }

    // MARK: geometry

    private func x(_ time: Double, _ size: CGSize) -> CGFloat {
        inset + CGFloat(time / max(model.shot.duration, 0.001)) * (size.width - 2 * inset)
    }

    private func time(_ x: CGFloat, _ size: CGSize) -> Double {
        Double((x - inset) / max(size.width - 2 * inset, 1)) * model.shot.duration
    }

    private func y(_ target: TrackTarget, _ value: Double, _ size: CGSize) -> CGFloat {
        size.height - inset - CGFloat(model.normalized(target, value)) * (size.height - 2 * inset)
    }

    private func value(_ target: TrackTarget, _ y: CGFloat, _ size: CGSize) -> Double {
        model.denormalized(target, Double((size.height - inset - y) / max(size.height - 2 * inset, 1)))
    }

    private func point(_ target: TrackTarget, _ key: Keyframe, _ size: CGSize) -> CGPoint {
        CGPoint(x: x(key.time, size), y: y(target, key.value, size))
    }

    private func handlePoint(_ target: TrackTarget, _ key: Keyframe, _ handle: Keyframe.Handle, _ size: CGSize) -> CGPoint {
        CGPoint(x: x(key.time + handle.dt, size), y: y(target, key.value + handle.dv, size))
    }

    // MARK: drawing

    private func draw(in context: inout GraphicsContext, size: CGSize) {
        let duration = model.shot.duration
        let step = gridStep(duration: duration, width: size.width)
        var tick = 0.0
        while tick <= duration + 0.0001 {
            var line = Path()
            line.move(to: CGPoint(x: x(tick, size), y: inset))
            line.addLine(to: CGPoint(x: x(tick, size), y: size.height - inset))
            context.stroke(line, with: .color(.secondary.opacity(0.18)), lineWidth: 0.5)
            context.draw(Text(String(format: "%g", tick)).font(.caption2).foregroundStyle(.secondary),
                         at: CGPoint(x: x(tick, size) + 3, y: 2), anchor: .topLeading)
            tick += step
        }

        // Limits of the selected track: the curve cannot leave this band.
        let selected = model.selection
        let range = model.range(selected)
        for (bound, anchor) in [(range.upperBound, UnitPoint.bottomTrailing), (range.lowerBound, UnitPoint.topTrailing)] {
            let limitY = y(selected, bound, size)
            var line = Path()
            line.move(to: CGPoint(x: inset, y: limitY))
            line.addLine(to: CGPoint(x: size.width - inset, y: limitY))
            context.stroke(line, with: .color(selected.color.opacity(0.35)), style: StrokeStyle(lineWidth: 0.5, dash: [4, 3]))
            context.draw(Text(model.format(selected, bound)).font(.caption2).foregroundStyle(.secondary),
                         at: CGPoint(x: size.width - inset, y: limitY + (anchor == .topTrailing ? -12 : 12)), anchor: .trailing)
        }

        for track in model.shot.tracks {
            let isSelected = track.target == selected
            var path = Path()
            let samples = max(Int(size.width / 2), 50)
            for index in 0...samples {
                let t = duration * Double(index) / Double(samples)
                guard let v = track.value(at: t) else { continue }
                let p = CGPoint(x: x(t, size), y: y(track.target, v, size))
                if index == 0 { path.move(to: p) } else { path.addLine(to: p) }
            }
            context.stroke(path, with: .color(track.target.color.opacity(isSelected ? 1 : 0.3)), lineWidth: isSelected ? 2 : 1)
            for key in track.keyframes {
                let p = point(track.target, key, size)
                let half: CGFloat = isSelected ? 5 : 3
                var diamond = Path()
                diamond.move(to: CGPoint(x: p.x, y: p.y - half))
                diamond.addLine(to: CGPoint(x: p.x + half, y: p.y))
                diamond.addLine(to: CGPoint(x: p.x, y: p.y + half))
                diamond.addLine(to: CGPoint(x: p.x - half, y: p.y))
                diamond.closeSubpath()
                context.fill(diamond, with: .color(track.target.color.opacity(isSelected ? 1 : 0.4)))
                if isSelected, key.id == model.selectedKey {
                    context.stroke(diamond, with: .color(.primary), lineWidth: 1.5)
                    drawHandles(in: &context, track: track, key: key, size: size)
                }
            }
        }

        var playhead = Path()
        playhead.move(to: CGPoint(x: x(model.playhead, size), y: 0))
        playhead.addLine(to: CGPoint(x: x(model.playhead, size), y: size.height))
        context.stroke(playhead, with: .color(.primary), lineWidth: 1)
    }

    private func drawHandles(in context: inout GraphicsContext, track: Track, key: Keyframe, size: CGSize) {
        guard let index = track.keyframes.firstIndex(where: { $0.id == key.id }) else { return }
        var ends: [CGPoint] = []
        if key.interpolation == .bezier, index + 1 < track.keyframes.count {
            ends.append(handlePoint(track.target, key, key.outgoing, size))
        }
        if index > 0, track.keyframes[index - 1].interpolation == .bezier {
            ends.append(handlePoint(track.target, key, key.incoming, size))
        }
        let origin = point(track.target, key, size)
        for end in ends {
            var arm = Path()
            arm.move(to: origin)
            arm.addLine(to: end)
            context.stroke(arm, with: .color(.secondary), lineWidth: 1)
            context.fill(Path(ellipseIn: CGRect(x: end.x - 4, y: end.y - 4, width: 8, height: 8)), with: .color(.primary))
        }
    }

    private func gridStep(duration: Double, width: CGFloat) -> Double {
        let wanted = duration / max(Double(width) / 70, 1)
        for candidate in [0.1, 0.2, 0.5, 1, 2, 5, 10, 30, 60, 120, 300, 600] where candidate >= wanted {
            return candidate
        }
        return 600
    }

    // MARK: interaction

    private func hit(_ a: CGPoint, _ b: CGPoint) -> Bool {
        hypot(a.x - b.x, a.y - b.y) <= 9
    }

    private func dragChanged(_ gesture: DragGesture.Value, size: CGSize) {
        let target = model.selection
        if drag == nil {
            guard !model.isBusy else { return }
            drag = begin(at: gesture.startLocation, size: size)
            if drag != .scrub { model.beginEdit() }
        }
        let location = gesture.location
        switch drag {
        case .key(let id):
            let newTime = model.snapped(time(location.x, size))
            let newValue = value(target, location.y, size)
            model.edit { shot in shot.edit(target) { track in track.moveKey(id, time: newTime, value: newValue) } }
        case .outgoing(let id), .incoming(let id):
            guard let key = model.shot.track(target)?.keyframes.first(where: { $0.id == id }) else { return }
            let range = model.range(target)
            let span = range.upperBound - range.lowerBound
            let fraction = Double((size.height - inset - location.y) / max(size.height - 2 * inset, 1))
            let handle = Keyframe.Handle(dt: time(location.x, size) - key.time,
                                         dv: range.lowerBound + fraction * span - key.value)
            let isOutgoing = drag == .outgoing(id)
            model.edit { shot in
                shot.edit(target) { track in
                    track.update(id) { changed in
                        if isOutgoing { changed.outgoing = handle } else { changed.incoming = handle }
                    }
                }
            }
        case .scrub:
            model.playhead = model.snapped(time(location.x, size))
        case nil:
            break
        }
    }

    private func begin(at start: CGPoint, size: CGSize) -> DragKind {
        let target = model.selection
        if let track = model.shot.track(target) {
            if let id = model.selectedKey, let key = track.keyframes.first(where: { $0.id == id }),
               let index = track.keyframes.firstIndex(where: { $0.id == id }) {
                if key.interpolation == .bezier, index + 1 < track.keyframes.count,
                   hit(start, handlePoint(target, key, key.outgoing, size)) { return .outgoing(id) }
                if index > 0, track.keyframes[index - 1].interpolation == .bezier,
                   hit(start, handlePoint(target, key, key.incoming, size)) { return .incoming(id) }
            }
            if let key = track.keyframes.first(where: { hit(start, point(target, $0, size)) }) {
                model.selectedKey = key.id
                return .key(key.id)
            }
        }
        if NSEvent.modifierFlags.contains(.option) {
            let newTime = model.snapped(time(start.x, size))
            let newValue = value(target, start.y, size)
            var created: Keyframe.ID?
            model.beginEdit()
            model.edit { shot in shot.edit(target) { track in created = track.setKey(time: newTime, value: newValue) } }
            if let created {
                model.selectedKey = created
                return .key(created)
            }
        }
        model.selectedKey = nil
        return .scrub
    }

    private func dragEnded() {
        if drag == .scrub, !model.isBusy { model.seekRig() }
        model.endEdit()
        drag = nil
    }
}
