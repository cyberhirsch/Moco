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
                let hidden = model.hiddenTracks.contains(target)
                HStack(spacing: 6) {
                    Button {
                        if hidden { model.hiddenTracks.remove(target) } else { model.hiddenTracks.insert(target) }
                    } label: {
                        Image(systemName: hidden ? "eye.slash" : "eye")
                            .foregroundStyle(hidden ? Color.secondary.opacity(0.6) : target.color)
                            .frame(width: 16)
                    }
                    .buttonStyle(.plain)
                    .help(hidden ? "Show this curve" : "Hide this curve")
                    .accessibilityLabel(hidden ? "Show \(target.title) curve" : "Hide \(target.title) curve")
                    Text(target.title).foregroundStyle(track == nil ? Color.secondary : Color.primary)
                    Spacer()
                    if let value = track?.value(at: model.playhead) {
                        Text(model.format(target, value)).monospacedDigit().foregroundStyle(.secondary)
                    }
                    KeyNavigator(target: target)
                }
                .padding(.vertical, 3)
                .padding(.horizontal, 6)
                .background(model.selection == target ? Color.accentColor.opacity(0.18) : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
                .onTapGesture {
                    model.selection = target
                    model.selectedKeys = []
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

    /// The interpolation shared by the selected keyframes, nil when they differ.
    private var sharedInterpolation: Interpolation? {
        let chosen = (model.shot.track(model.selection)?.keyframes ?? []).filter { model.selectedKeys.contains($0.id) }
        guard let first = chosen.first?.interpolation, chosen.allSatisfy({ $0.interpolation == first }) else { return nil }
        return first
    }

    private var header: some View {
        HStack(spacing: 8) {
            Button { model.jumpKey(nil, forward: false) } label: { Image(systemName: "backward.end.alt") }
                .help("Previous keyframe on any track (Opt-Cmd-Left)")
                .accessibilityLabel("Previous keyframe")
            Button { model.jumpKey(nil, forward: true) } label: { Image(systemName: "forward.end.alt") }
                .help("Next keyframe on any track (Opt-Cmd-Right)")
                .accessibilityLabel("Next keyframe")
            Text(model.selection.title).foregroundStyle(model.selection.color)

            if let key = selectedKeyframe {
                numberField("Time", value: key.time, unit: "s", width: 58) { model.setKey(key.id, time: $0) }
                if !model.selection.isStepped {
                    numberField("Value", value: key.value, unit: unit, width: 64) { model.setKey(key.id, value: $0) }
                }
            } else if model.selectedKeys.count > 1 {
                Text("\(model.selectedKeys.count) keyframes").foregroundStyle(.secondary)
            }

            if !model.selectedKeys.isEmpty {
                if !model.selection.isStepped {
                    Picker("Curve", selection: Binding(get: { sharedInterpolation }, set: { if let chosen = $0 { model.setInterpolation(chosen) } })) {
                        if sharedInterpolation == nil { Text("Mixed").tag(Interpolation?.none) }
                        Text("Linear").tag(Interpolation?.some(.linear))
                        Text("Ease").tag(Interpolation?.some(.ease))
                        Text("Bezier").tag(Interpolation?.some(.bezier))
                        Text("Hold").tag(Interpolation?.some(.hold))
                    }
                    .labelsHidden()
                    .frame(width: 84)
                    .help("How the value travels from this keyframe to the next")
                    Menu("Shape") {
                        Button("Flat handles") { model.shapeHandles(.flat) }
                        Button("Smooth handles") { model.shapeHandles(.smooth) }
                        Divider()
                        ForEach(AppModel.Easing.allCases) { easing in
                            Button(easing.rawValue) { model.applyEasing(easing) }
                        }
                    }
                    .frame(width: 70)
                    .help("Flat: comes to rest at the keyframe. Smooth: passes through without a kink. Easing shapes the segment after the keyframe.")
                }
                Button { model.deleteSelectedKeys() } label: { Image(systemName: "trash") }
                    .help("Delete the selected keyframes (Delete, with the curve area active)")
                    .accessibilityLabel("Delete keyframes")
            }
            Spacer()
            Toggle("Snap", isOn: $model.snap).toggleStyle(.checkbox)
                .help("Keyframes and the playhead snap to frames")
            Toggle("Fit", isOn: $model.fitValues).toggleStyle(.checkbox)
                .help("Scale the selected curve to its own keyframes instead of the axis's full travel")
            Toggle("Speed", isOn: $model.showSpeed).toggleStyle(.checkbox)
                .help("Show the selected axis's speed. Parts of the curve that are faster than the axis can go are drawn red.")
            Slider(value: $zoom, in: 1...12).frame(width: 80).help("Zoom the time axis")
            Button("1:1") { zoom = 1 }.help("Show the whole shot")
            Text(String(format: "%.2f s of %.0f s", model.playhead, model.shot.duration))
                .monospacedDigit().foregroundStyle(.secondary).frame(width: 104, alignment: .trailing)
        }
        .font(.caption)
        .controlSize(.small)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
    }

    private var unit: String {
        if case .axis(let axis) = model.selection { return axis.unit }
        return ""
    }

    private func numberField(_ label: String, value: Double, unit: String, width: CGFloat,
                             set: @escaping (Double) -> Void) -> some View {
        HStack(spacing: 2) {
            Text(label).foregroundStyle(.secondary)
            TextField(label, value: Binding(get: { value }, set: { set($0) }),
                      format: .number.precision(.fractionLength(0...3)))
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.trailing)
                .frame(width: width)
                .labelsHidden()
            if !unit.isEmpty { Text(unit).foregroundStyle(.secondary) }
        }
    }
}

/// Previous keyframe, keyframe toggle, next keyframe for one track.
struct KeyNavigator: View {
    @EnvironmentObject var model: AppModel
    let target: TrackTarget

    var body: some View {
        HStack(spacing: 1) {
            arrow(forward: false)
            KeyButton(target: target)
            arrow(forward: true)
        }
    }

    private func arrow(forward: Bool) -> some View {
        let keys = model.shot.track(target)?.keyframes ?? []
        let tolerance = model.keyTolerance
        let available = keys.contains { forward ? $0.time > model.playhead + tolerance : $0.time < model.playhead - tolerance }
        return Button { model.jumpKey(target, forward: forward) } label: {
            Image(systemName: forward ? "chevron.right" : "chevron.left")
                .font(.caption2.weight(.semibold))
                .frame(width: 12, height: 16)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(available ? Color.primary : Color.secondary.opacity(0.35))
        .disabled(!available || model.isBusy)
        .help(forward ? "Go to the next \(target.title.lowercased()) keyframe" : "Go to the previous \(target.title.lowercased()) keyframe")
        .accessibilityLabel(forward ? "Next \(target.title) keyframe" : "Previous \(target.title) keyframe")
    }
}

/// Curves of all tracks over time. The selected track is editable:
/// - drag a keyframe to move it, with several selected they move together;
/// - Shift-click adds a keyframe to the selection, Shift-drag on empty space selects with a box;
/// - drag a bezier handle to shape the curve;
/// - Option-click or double-click adds a keyframe;
/// - with the curve area active, Delete removes the selection and the arrow keys nudge it;
/// - drag anywhere else to move the playhead.
struct CurveEditor: View {
    @EnvironmentObject var model: AppModel
    @State private var drag: DragKind?
    /// Time and value of the selected keyframes when a move began.
    @State private var origin: [Keyframe.ID: (time: Double, value: Double)] = [:]
    @State private var box: CGRect?
    @State private var lastClick: (time: Date, at: CGPoint)?
    @FocusState private var focused: Bool

    private enum DragKind: Equatable {
        case keys(anchor: Keyframe.ID)
        case outgoing(Keyframe.ID)
        case incoming(Keyframe.ID)
        case box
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
                    .onEnded { gesture in dragEnded(gesture, size: size) }
            )
        }
        .background(Color(nsColor: .textBackgroundColor).opacity(0.4))
        // Keys act on the curves only while the curve area has the focus, so Delete and the
        // arrows keep working normally in the text fields.
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onDeleteCommand { model.deleteSelectedKeys() }
        .onMoveCommand { direction in
            switch direction {
            case .left: model.nudgeSelectedKeys(frames: -1, valueSteps: 0)
            case .right: model.nudgeSelectedKeys(frames: 1, valueSteps: 0)
            case .up: model.nudgeSelectedKeys(frames: 0, valueSteps: 1)
            case .down: model.nudgeSelectedKeys(frames: 0, valueSteps: -1)
            default: break
            }
        }
    }

    // MARK: geometry

    private func x(_ time: Double, _ size: CGSize) -> CGFloat {
        inset + CGFloat(time / max(model.shot.duration, 0.001)) * (size.width - 2 * inset)
    }

    private func time(_ x: CGFloat, _ size: CGSize) -> Double {
        Double((x - inset) / max(size.width - 2 * inset, 1)) * model.shot.duration
    }

    /// 0...1 up the editor for a value. Stepped camera settings keep their stop scale; everything
    /// else is linear inside the band the editor shows for that track.
    private func fraction(_ target: TrackTarget, _ value: Double) -> Double {
        if target.isStepped { return model.normalized(target, value) }
        let band = model.displayRange(target)
        return (value - band.lowerBound) / max(band.upperBound - band.lowerBound, 1e-9)
    }

    private func y(_ target: TrackTarget, _ value: Double, _ size: CGSize) -> CGFloat {
        size.height - inset - CGFloat(fraction(target, value)) * (size.height - 2 * inset)
    }

    /// The value under a point, before clamping to what the axis or camera allows.
    private func rawValue(_ target: TrackTarget, _ y: CGFloat, _ size: CGSize) -> Double {
        let f = Double((size.height - inset - y) / max(size.height - 2 * inset, 1))
        if target.isStepped { return model.denormalized(target, f) }
        let band = model.displayRange(target)
        return band.lowerBound + f * (band.upperBound - band.lowerBound)
    }

    private func value(_ target: TrackTarget, _ y: CGFloat, _ size: CGSize) -> Double {
        let range = model.range(target)
        return min(max(rawValue(target, y, size), range.lowerBound), range.upperBound)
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

        let selected = model.selection
        drawValueGrid(in: &context, target: selected, size: size)
        if model.showSpeed { drawSpeed(in: &context, target: selected, size: size) }

        for track in model.shot.tracks where !model.hiddenTracks.contains(track.target) || track.target == selected {
            let isSelected = track.target == selected
            let limit = isSelected ? model.maxRate(track.target) : nil
            var path = Path()
            var tooFast = Path()
            let samples = max(Int(size.width / 2), 50)
            var previous: CGPoint?
            for index in 0...samples {
                let t = duration * Double(index) / Double(samples)
                guard let v = track.value(at: t) else { continue }
                let p = CGPoint(x: x(t, size), y: y(track.target, v, size))
                if let previous {
                    path.addLine(to: p)
                    if let limit, abs(track.rate(at: t)) > limit * 1.001 {
                        tooFast.move(to: previous)
                        tooFast.addLine(to: p)
                    }
                } else {
                    path.move(to: p)
                }
                previous = p
            }
            context.stroke(path, with: .color(track.target.color.opacity(isSelected ? 1 : 0.3)), lineWidth: isSelected ? 2 : 1)
            context.stroke(tooFast, with: .color(.red), lineWidth: 3)
            for key in track.keyframes {
                let p = point(track.target, key, size)
                let chosen = isSelected && model.selectedKeys.contains(key.id)
                let half: CGFloat = isSelected ? 5 : 3
                var diamond = Path()
                diamond.move(to: CGPoint(x: p.x, y: p.y - half))
                diamond.addLine(to: CGPoint(x: p.x + half, y: p.y))
                diamond.addLine(to: CGPoint(x: p.x, y: p.y + half))
                diamond.addLine(to: CGPoint(x: p.x - half, y: p.y))
                diamond.closeSubpath()
                context.fill(diamond, with: .color(track.target.color.opacity(isSelected ? 1 : 0.4)))
                if chosen {
                    context.stroke(diamond, with: .color(.primary), lineWidth: 1.5)
                    if model.selectedKeys.count == 1 { drawHandles(in: &context, track: track, key: key, size: size) }
                }
            }
        }

        if let box {
            context.fill(Path(box), with: .color(.accentColor.opacity(0.12)))
            context.stroke(Path(box), with: .color(.accentColor.opacity(0.7)), lineWidth: 1)
        }

        var playhead = Path()
        playhead.move(to: CGPoint(x: x(model.playhead, size), y: 0))
        playhead.addLine(to: CGPoint(x: x(model.playhead, size), y: size.height))
        context.stroke(playhead, with: .color(.primary), lineWidth: 1)
    }

    /// Horizontal lines with values for the selected track; its travel limits are dashed.
    private func drawValueGrid(in context: inout GraphicsContext, target: TrackTarget, size: CGSize) {
        let range = model.range(target)
        let band = target.isStepped ? range : model.displayRange(target)
        if !target.isStepped {
            for index in 0...4 {
                let value = band.lowerBound + (band.upperBound - band.lowerBound) * Double(index) / 4
                guard value > range.lowerBound, value < range.upperBound else { continue }
                let lineY = y(target, value, size)
                var line = Path()
                line.move(to: CGPoint(x: inset, y: lineY))
                line.addLine(to: CGPoint(x: size.width - inset, y: lineY))
                context.stroke(line, with: .color(.secondary.opacity(0.12)), lineWidth: 0.5)
                context.draw(Text(model.format(target, value)).font(.caption2).foregroundStyle(.secondary),
                             at: CGPoint(x: size.width - inset, y: lineY - 7), anchor: .trailing)
            }
        }
        for bound in [range.upperBound, range.lowerBound] where bound >= band.lowerBound - 1e-9 && bound <= band.upperBound + 1e-9 {
            let limitY = y(target, bound, size)
            var line = Path()
            line.move(to: CGPoint(x: inset, y: limitY))
            line.addLine(to: CGPoint(x: size.width - inset, y: limitY))
            context.stroke(line, with: .color(target.color.opacity(0.35)), style: StrokeStyle(lineWidth: 0.5, dash: [4, 3]))
            context.draw(Text(model.format(target, bound)).font(.caption2).foregroundStyle(.secondary),
                         at: CGPoint(x: size.width - inset, y: limitY + (bound == range.upperBound ? 8 : -8)), anchor: .trailing)
        }
    }

    /// The selected axis's speed as a filled strip along the bottom; its top edge is the axis's top speed.
    private func drawSpeed(in context: inout GraphicsContext, target: TrackTarget, size: CGSize) {
        guard let track = model.shot.track(target), let limit = model.maxRate(target), limit > 0 else { return }
        let height = (size.height - 2 * inset) * 0.3
        let base = size.height - inset
        var area = Path()
        area.move(to: CGPoint(x: x(0, size), y: base))
        let samples = max(Int(size.width / 2), 50)
        for index in 0...samples {
            let t = model.shot.duration * Double(index) / Double(samples)
            let share = min(abs(track.rate(at: t)) / limit, 1.15)
            area.addLine(to: CGPoint(x: x(t, size), y: base - CGFloat(share) * height))
        }
        area.addLine(to: CGPoint(x: x(model.shot.duration, size), y: base))
        area.closeSubpath()
        context.fill(area, with: .color(target.color.opacity(0.16)))
        var top = Path()
        top.move(to: CGPoint(x: inset, y: base - height))
        top.addLine(to: CGPoint(x: size.width - inset, y: base - height))
        context.stroke(top, with: .color(.red.opacity(0.5)), style: StrokeStyle(lineWidth: 0.5, dash: [2, 3]))
        let unit = target == .axis(.slide) ? "mm/s" : "°/s"
        context.draw(Text(String(format: "top speed %.1f %@", limit, unit)).font(.caption2).foregroundStyle(.secondary),
                     at: CGPoint(x: inset + 2, y: base - height - 7), anchor: .leading)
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
            focused = true
            drag = begin(at: gesture.startLocation, size: size)
            if drag != .scrub, drag != .box { model.beginEdit() }
        }
        let location = gesture.location
        switch drag {
        case .keys(let anchor):
            moveKeys(anchor: anchor, from: gesture.startLocation, to: location, size: size)
        case .outgoing(let id), .incoming(let id):
            guard let key = model.shot.track(target)?.keyframes.first(where: { $0.id == id }) else { return }
            let handle = Keyframe.Handle(dt: time(location.x, size) - key.time,
                                         dv: rawValue(target, location.y, size) - key.value)
            let isOutgoing = drag == .outgoing(id)
            model.edit { shot in
                shot.edit(target) { track in
                    track.update(id) { changed in
                        if isOutgoing { changed.outgoing = handle } else { changed.incoming = handle }
                    }
                }
            }
        case .box:
            let start = gesture.startLocation
            let rect = CGRect(x: min(start.x, location.x), y: min(start.y, location.y),
                              width: abs(location.x - start.x), height: abs(location.y - start.y))
            box = rect
            let inside = (model.shot.track(target)?.keyframes ?? []).filter { rect.contains(point(target, $0, size)) }
            model.selectedKeys = Set(inside.map(\.id))
        case .scrub:
            model.playhead = model.snapped(time(location.x, size))
        case nil:
            break
        }
    }

    /// Moves the selected keyframes by the drag. One keyframe follows the pointer exactly; several
    /// keep their spacing, and stepped camera settings only move in time.
    private func moveKeys(anchor: Keyframe.ID, from start: CGPoint, to location: CGPoint, size: CGSize) {
        let target = model.selection
        guard let anchorOrigin = origin[anchor] else { return }
        if origin.count == 1 {
            let newTime = model.snapped(time(location.x, size))
            let newValue = value(target, location.y, size)
            model.edit { shot in shot.edit(target) { $0.moveKey(anchor, time: newTime, value: newValue) } }
            return
        }
        let range = model.range(target)
        let snappedAnchor = model.snapped(anchorOrigin.time + time(location.x, size) - time(start.x, size))
        let dt = snappedAnchor - anchorOrigin.time
        let dv = target.isStepped ? 0 : rawValue(target, location.y, size) - rawValue(target, start.y, size)
        // Keyframes cannot pass their neighbours, so the ones in front go first.
        let order = origin.sorted { dt > 0 ? $0.value.time > $1.value.time : $0.value.time < $1.value.time }
        model.edit { shot in
            shot.edit(target) { track in
                for (id, from) in order {
                    track.moveKey(id, time: min(max(from.time + dt, 0), model.shot.duration),
                                  value: min(max(from.value + dv, range.lowerBound), range.upperBound))
                }
            }
        }
    }

    private func begin(at start: CGPoint, size: CGSize) -> DragKind {
        let target = model.selection
        let shift = NSEvent.modifierFlags.contains(.shift)
        let doubleClick = lastClick.map { Date().timeIntervalSince($0.time) < 0.35 && hit($0.at, start) } ?? false
        lastClick = (Date(), start)

        if let track = model.shot.track(target) {
            if let id = model.selectedKey, let key = track.keyframes.first(where: { $0.id == id }),
               let index = track.keyframes.firstIndex(where: { $0.id == id }) {
                if key.interpolation == .bezier, index + 1 < track.keyframes.count,
                   hit(start, handlePoint(target, key, key.outgoing, size)) { return .outgoing(id) }
                if index > 0, track.keyframes[index - 1].interpolation == .bezier,
                   hit(start, handlePoint(target, key, key.incoming, size)) { return .incoming(id) }
            }
            if let key = track.keyframes.first(where: { hit(start, point(target, $0, size)) }) {
                if shift {
                    if model.selectedKeys.contains(key.id) { model.selectedKeys.remove(key.id) } else { model.selectedKeys.insert(key.id) }
                } else if !model.selectedKeys.contains(key.id) {
                    model.selectedKeys = [key.id]
                }
                guard model.selectedKeys.contains(key.id) else { return .box }
                rememberOrigin(track)
                return .keys(anchor: key.id)
            }
        }
        if NSEvent.modifierFlags.contains(.option) || doubleClick {
            let newTime = model.snapped(time(start.x, size))
            let newValue = value(target, start.y, size)
            var created: Keyframe.ID?
            model.beginEdit()
            model.edit { shot in shot.edit(target) { track in created = track.setKey(time: newTime, value: newValue) } }
            if let created, let track = model.shot.track(target) {
                model.selectedKeys = [created]
                rememberOrigin(track)
                return .keys(anchor: created)
            }
        }
        if shift { return .box }
        model.selectedKeys = []
        return .scrub
    }

    private func rememberOrigin(_ track: Track) {
        origin = [:]
        for key in track.keyframes where model.selectedKeys.contains(key.id) {
            origin[key.id] = (key.time, key.value)
        }
    }

    private func dragEnded(_ gesture: DragGesture.Value, size: CGSize) {
        if drag == .scrub, !model.isBusy { model.seekRig() }
        model.endEdit()
        drag = nil
        box = nil
        origin = [:]
    }
}
