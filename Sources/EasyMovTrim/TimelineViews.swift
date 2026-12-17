import SwiftUI
import AVKit

// MARK: - Video surface

struct PlayerSurface: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = player
        view.controlsStyle = .none
        view.videoGravity = .resizeAspect
        view.showsFullScreenToggleButton = false
        return view
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        if nsView.player !== player { nsView.player = player }
    }
}

// MARK: - Transport

struct TransportBar: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        HStack(spacing: 14) {
            Text(TimeFormat.timecode(model.currentTime))
                .font(.system(size: 15, weight: .medium, design: .monospaced))
                .frame(width: 120, alignment: .leading)

            Spacer()

            Group {
                iconButton("arrow.left.to.line", help: "IN 点へ移動 (Home)") { model.seek(to: model.inPoint) }
                iconButton("chevron.left", help: "1 フレーム戻る (←)") { model.stepFrames(-1) }
                Button(action: model.togglePlay) {
                    Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 18))
                        .frame(width: 44, height: 30)
                }
                .help("再生 / 一時停止 (Space)")
                iconButton("chevron.right", help: "1 フレーム進む (→)") { model.stepFrames(1) }
                iconButton("arrow.right.to.line", help: "OUT 点へ移動 (End)") { model.seek(to: model.outPoint) }
            }

            Divider().frame(height: 20)

            Button {
                model.playRange()
            } label: {
                Label("範囲を再生", systemImage: "play.rectangle")
            }
            .help("IN 点から OUT 点までを再生します")

            Toggle(isOn: $model.loopRange) {
                Label("ループ", systemImage: "repeat")
            }
            .toggleStyle(.button)
            .help("トリム範囲をループ再生 (L)")

            Spacer()

            Text(TimeFormat.timecode(model.duration))
                .font(.system(size: 13, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 120, alignment: .trailing)
        }
        .disabled(model.asset == nil)
    }

    private func iconButton(_ name: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).frame(width: 22, height: 22)
        }
        .buttonStyle(.borderless)
        .help(help)
    }
}

// MARK: - Range playback bar

/// A second playback bar covering only the trim range. Shown while range playback is active.
struct RangePlaybackBar: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        HStack(spacing: 10) {
            Button(action: model.togglePlay) {
                Image(systemName: model.isPlaying ? "pause.fill" : "play.fill").frame(width: 18, height: 18)
            }
            .buttonStyle(.borderless)
            .help("範囲の再生 / 一時停止 (Space)")

            Text("範囲")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.yellow)
            Text(TimeFormat.timecode(model.currentTime - model.inPoint))
                .font(.system(size: 12, design: .monospaced))

            GeometryReader { geo in
                let w = max(geo.size.width, 1)
                let x = w * CGFloat(model.rangeFraction)
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.secondary.opacity(0.3)).frame(height: 6)
                    Capsule().fill(Color.yellow).frame(width: x, height: 6)
                    Circle().fill(Color.white).frame(width: 14, height: 14).shadow(radius: 1)
                        .offset(x: (x - 7).clamped(0, max(0, w - 14)))
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                    model.seekInRange(fraction: Double(v.location.x / w))
                })
            }
            .frame(height: 20)
            .accessibilityLabel("範囲の再生位置")

            Text(TimeFormat.timecode(model.rangeDuration))
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(.secondary)

            Button { model.exitRangeMode() } label: { Image(systemName: "xmark") }
                .buttonStyle(.borderless)
                .help("範囲再生を終えて、全体の再生に戻る")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.yellow.opacity(0.1)))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.yellow.opacity(0.45), lineWidth: 1))
    }
}

// MARK: - Timeline with thumbnails and trim handles

/// Draws only the visible window (`visibleStart` ... + `visibleSpan`) of the video.
struct TimelineStrip: View {
    @EnvironmentObject var model: AppModel
    @State private var dragTarget: DragTarget?

    private enum DragTarget { case inHandle, outHandle, playhead }

    private let rulerHeight: CGFloat = 18
    private let stripHeight: CGFloat = 58
    private let handleWidth: CGFloat = 10

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let xIn = x(model.inPoint, width)
            let xOut = x(model.outPoint, width)
            let xNow = x(model.currentTime, width)
            let dimLeft = xIn.clamped(0, width)
            let dimRight = xOut.clamped(0, width)

            ZStack(alignment: .topLeading) {
                TimeRuler(start: model.visibleStart, span: model.visibleSpan, duration: model.duration)
                    .frame(width: width, height: rulerHeight)

                ThumbnailStrip(height: stripHeight)
                    .frame(width: width, height: stripHeight)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .offset(y: rulerHeight)

                // Dim outside the range
                Rectangle().fill(Color.black.opacity(0.62))
                    .frame(width: dimLeft, height: stripHeight)
                    .offset(y: rulerHeight)
                Rectangle().fill(Color.black.opacity(0.62))
                    .frame(width: width - dimRight, height: stripHeight)
                    .offset(x: dimRight, y: rulerHeight)

                rangeFrame(xIn: xIn, xOut: xOut, width: width)
                    .offset(y: rulerHeight)

                // Playhead
                if xNow >= -1 && xNow <= width + 1 {
                    ZStack(alignment: .top) {
                        Rectangle().fill(Color.red).frame(width: 2, height: rulerHeight + stripHeight + 4)
                        Triangle().fill(Color.red).frame(width: 11, height: 8)
                    }
                    .frame(width: 11)
                    .offset(x: xNow - 5.5)
                    .allowsHitTesting(false)
                }
            }
            .background(TimelineScrollCatcher(model: model))
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard model.duration > 0 else { return }
                        if dragTarget == nil {
                            model.commitPendingEdits()
                            dragTarget = pickTarget(at: value.startLocation, width: width, xIn: xIn, xOut: xOut)
                        }
                        let t = time(at: value.location.x, width)
                        switch dragTarget {
                        case .inHandle:
                            model.setIn(t)
                            model.seek(to: model.inPoint)
                        case .outHandle:
                            model.setOut(t)
                            model.seek(to: model.outPoint)
                        default:
                            model.scrub(to: t)
                        }
                    }
                    .onEnded { _ in dragTarget = nil }
            )
        }
        .frame(height: rulerHeight + stripHeight + 4)
        .disabled(model.asset == nil)
    }

    /// Yellow frame and handles; edges outside the visible window are left open.
    @ViewBuilder
    private func rangeFrame(xIn: CGFloat, xOut: CGFloat, width: CGFloat) -> some View {
        let left = xIn.clamped(0, width)
        let right = xOut.clamped(0, width)
        ZStack(alignment: .topLeading) {
            if right > left {
                VStack(spacing: 0) {
                    Rectangle().fill(Color.yellow).frame(height: 3)
                    Spacer(minLength: 0)
                    Rectangle().fill(Color.yellow).frame(height: 3)
                }
                .frame(width: right - left, height: stripHeight)
                .offset(x: left)
            }
            if xIn >= -0.5 && xIn <= width { handle(left: true).offset(x: min(xIn, width - handleWidth)) }
            if xOut >= 0 && xOut <= width + 0.5 { handle(left: false).offset(x: max(0, xOut - handleWidth)) }
        }
        .frame(width: width, height: stripHeight, alignment: .topLeading)
        .clipped()
        .allowsHitTesting(false)
    }

    private func handle(left: Bool) -> some View {
        UnevenRoundedRectangle(
            topLeadingRadius: left ? 4 : 0, bottomLeadingRadius: left ? 4 : 0,
            bottomTrailingRadius: left ? 0 : 4, topTrailingRadius: left ? 0 : 4)
            .fill(Color.yellow)
            .frame(width: handleWidth, height: stripHeight)
            .overlay(
                Image(systemName: left ? "chevron.compact.left" : "chevron.compact.right")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Color.black.opacity(0.7))
            )
            .allowsHitTesting(false)
    }

    private func pickTarget(at point: CGPoint, width: CGFloat, xIn: CGFloat, xOut: CGFloat) -> DragTarget {
        guard point.y >= rulerHeight else { return .playhead }
        let dIn = abs(point.x - (xIn + handleWidth / 2))
        let dOut = abs(point.x - (xOut - handleWidth / 2))
        let grab: CGFloat = 12
        if dIn <= grab || dOut <= grab {
            return dIn <= dOut ? .inHandle : .outHandle
        }
        return .playhead
    }

    private func x(_ t: Double, _ width: CGFloat) -> CGFloat {
        guard model.visibleSpan > 0 else { return 0 }
        return CGFloat((t - model.visibleStart) / model.visibleSpan) * width
    }

    /// Positions slightly past an edge map outside the window, which scrolls the timeline while dragging.
    private func time(at x: CGFloat, _ width: CGFloat) -> Double {
        guard width > 0 else { return 0 }
        let fraction = Double(x / width).clamped(-0.02, 1.02)
        return (model.visibleStart + fraction * model.visibleSpan).clamped(0, model.duration)
    }
}

/// Frames at their own aspect ratio on a time grid, so they scroll together with the ruler.
struct ThumbnailStrip: View {
    @EnvironmentObject var model: AppModel
    let height: CGFloat

    private struct Cell { let time: Double; let x: CGFloat }
    private struct Layout { var cells: [Cell] = []; var width: CGFloat = 1; var duration: Double = 0 }

    var body: some View {
        GeometryReader { geo in
            let layout = makeLayout(width: geo.size.width)
            Canvas { ctx, size in
                ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black.opacity(0.85)))
                for cell in layout.cells {
                    guard let image = nearest(to: cell.time) else { continue }
                    let rect = CGRect(x: cell.x, y: 0, width: layout.width + 0.5, height: size.height)
                    let scale = max(rect.width / max(image.size.width, 1), rect.height / max(image.size.height, 1))
                    let drawn = CGSize(width: image.size.width * scale, height: image.size.height * scale)
                    ctx.drawLayer { layer in
                        layer.clip(to: Path(rect))
                        layer.draw(Image(nsImage: image), in: CGRect(
                            x: rect.midX - drawn.width / 2, y: rect.midY - drawn.height / 2,
                            width: drawn.width, height: drawn.height))
                    }
                }
            }
            .onChange(of: model.visibleStart) { _, _ in requestDetail(layout) }
            .onChange(of: model.visibleSpan) { _, _ in requestDetail(layout) }
        }
    }

    private func requestDetail(_ layout: Layout) {
        guard model.isZoomed else { return }
        model.requestDetailThumbnails(cellTimes: layout.cells.map(\.time), cellDuration: layout.duration)
    }

    private func makeLayout(width: CGFloat) -> Layout {
        guard model.visibleSpan > 0, width > 0, let first = model.thumbnails.first?.image else { return Layout() }
        let aspect: CGFloat = max(0.3, first.size.width / max(first.size.height, 1))
        let wholeWidth: Double = Double(width) * model.zoom
        let count: Double = max(1, (wholeWidth / Double(height * aspect)).rounded(.up))
        let cellDuration: Double = model.duration / count
        let cellWidth: CGFloat = CGFloat(wholeWidth / count)
        let firstIndex = Int(model.visibleStart / cellDuration)
        let lastIndex = min(Int(count) - 1, Int((model.visibleStart + model.visibleSpan) / cellDuration))
        var layout = Layout(cells: [], width: cellWidth, duration: cellDuration)
        guard lastIndex >= firstIndex else { return layout }
        for i in firstIndex...lastIndex {
            let start: Double = Double(i) * cellDuration
            let x: Double = (start - model.visibleStart) / model.visibleSpan * Double(width)
            layout.cells.append(Cell(time: start + cellDuration / 2, x: CGFloat(x)))
        }
        return layout
    }

    private func nearest(to time: Double) -> NSImage? {
        let all = model.thumbnails
        guard !all.isEmpty else { return nil }
        var lo = 0, hi = all.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if all[mid].time < time { lo = mid + 1 } else { hi = mid }
        }
        if lo == 0 { return all[0].image }
        if lo == all.count { return all[lo - 1].image }
        return time - all[lo - 1].time <= all[lo].time - time ? all[lo - 1].image : all[lo].image
    }
}

/// Trackpad / wheel over the timeline: scroll to pan, pinch or ⌘ + scroll to zoom at the pointer.
struct TimelineScrollCatcher: NSViewRepresentable {
    let model: AppModel

    func makeNSView(context: Context) -> CatcherView { CatcherView(model: model) }
    func updateNSView(_ nsView: CatcherView, context: Context) {}

    final class CatcherView: NSView {
        private let model: AppModel
        private var monitor: Any?

        init(model: AppModel) {
            self.model = model
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { fatalError("not used") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .magnify]) { [weak self] event in
                guard let self else { return event }
                return self.consume(event) ? nil : event
            }
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }

        private func consume(_ event: NSEvent) -> Bool {
            guard event.window === window, model.duration > 0, !model.isBusy, bounds.width > 0 else { return false }
            let point = convert(event.locationInWindow, from: nil)
            guard bounds.contains(point) else { return false }
            let anchor = model.visibleStart + Double(point.x / bounds.width) * model.visibleSpan
            if event.type == .magnify {
                model.zoomTimeline(by: max(0.2, 1 + Double(event.magnification)), anchor: anchor)
                return true
            }
            let precise = event.hasPreciseScrollingDeltas
            if event.modifierFlags.contains(.command) {
                let delta = Double(event.scrollingDeltaY) * (precise ? 0.01 : 0.1)
                model.zoomTimeline(by: exp(delta), anchor: anchor)
                return true
            }
            let dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
            let delta = Double(abs(dx) >= abs(dy) ? dx : dy) * (precise ? 1 : 12)
            model.scrollTimeline(to: model.visibleStart - delta / Double(bounds.width) * model.visibleSpan)
            return true
        }
    }
}

/// Overview scroll bar plus zoom controls under the timeline.
struct TimelineZoomBar: View {
    @EnvironmentObject var model: AppModel
    @State private var dragOrigin: Double?

    var body: some View {
        HStack(spacing: 8) {
            overview
            Button { model.zoomTimeline(by: 1 / 1.5) } label: { Image(systemName: "minus.magnifyingglass") }
                .help("タイムラインを縮小 (⌘−)")
                .disabled(!model.isZoomed)
            Slider(value: Binding(get: { model.zoomPosition }, set: { model.setZoomPosition($0) }), in: 0...1)
                .frame(width: 110)
                .controlSize(.small)
                .help("タイムラインの拡大率（ピンチ、⌘ + スクロールでも変更できます）")
                .accessibilityLabel("タイムラインの拡大率")
            Button { model.zoomTimeline(by: 1.5) } label: { Image(systemName: "plus.magnifyingglass") }
                .help("タイムラインを拡大 (⌘+)")
            Text(zoomText)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 46, alignment: .trailing)
            Button("全体") { model.showWholeTimeline() }
                .help("動画全体を表示 (⌘0)")
            Button("範囲") { model.zoomToRange() }
                .help("トリム範囲に合わせて拡大 (⌘9)")
        }
        .buttonStyle(.borderless)
        .font(.system(size: 12))
        .disabled(model.asset == nil)
    }

    private var zoomText: String {
        model.zoom < 9.95 ? String(format: "%.1f×", model.zoom) : String(format: "%.0f×", model.zoom)
    }

    private var overview: some View {
        GeometryReader { geo in
            let w = max(geo.size.width, 1)
            let total = max(model.duration, 0.001)
            let thumb = max(16, w * CGFloat(model.visibleSpan / total))
            let travel = max(0, w - thumb)
            let hidden = max(total - model.visibleSpan, 0)
            let x = hidden > 0.0001 ? travel * CGFloat(model.visibleStart / hidden) : 0
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.18))
                Rectangle().fill(Color.yellow.opacity(0.35))
                    .frame(width: w * CGFloat(model.rangeDuration / total))
                    .offset(x: w * CGFloat(model.inPoint / total))
                Capsule().fill(Color.secondary.opacity(model.isZoomed ? 0.75 : 0.25))
                    .frame(width: thumb)
                    .offset(x: x)
            }
            .clipShape(Capsule())
            .frame(height: 8)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        guard travel > 0 else { return }
                        if dragOrigin == nil {
                            let onThumb = v.startLocation.x >= x && v.startLocation.x <= x + thumb
                            if !onThumb {
                                model.scrollTimeline(to: Double((v.startLocation.x - thumb / 2) / travel) * hidden)
                            }
                            dragOrigin = model.visibleStart
                        }
                        model.scrollTimeline(to: (dragOrigin ?? 0) + Double(v.translation.width / travel) * hidden)
                    }
                    .onEnded { _ in dragOrigin = nil }
            )
        }
        .frame(height: 16)
        .help("ドラッグで表示位置を移動")
    }
}

struct Triangle: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        p.closeSubpath()
        return p
    }
}

struct TimeRuler: View {
    let start: Double
    let span: Double
    let duration: Double

    var body: some View {
        Canvas { ctx, size in
            guard duration > 0, span > 0, size.width > 0 else { return }
            let pps = size.width / span
            let steps: [Double] = [0.01, 0.02, 0.05, 0.1, 0.2, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600, 7200]
            let major = steps.first { $0 * pps >= 78 } ?? 7200
            let minor = major / 5
            let decimals = major < 0.1 ? 2 : (major < 1 ? 1 : 0)
            // Begin one label early so a label cut off by the left edge still shows.
            var i = max(0, Int(start / major) * 5 - 5)
            while true {
                let t = Double(i) * minor
                if t > min(duration, start + span) + 0.0001 { break }
                let x = (t - start) * pps
                let isMajor = i % 5 == 0
                var path = Path()
                path.move(to: CGPoint(x: x, y: size.height - (isMajor ? 8 : 4)))
                path.addLine(to: CGPoint(x: x, y: size.height))
                ctx.stroke(path, with: .color(.secondary.opacity(isMajor ? 0.9 : 0.5)), lineWidth: 1)
                if isMajor {
                    let label = TimeFormat.short(t, decimals: decimals)
                    ctx.draw(Text(label).font(.system(size: 9, design: .monospaced)).foregroundColor(.secondary),
                             at: CGPoint(x: x + 3, y: 0), anchor: .topLeading)
                }
                i += 1
            }
        }
        .clipped()
    }
}

// MARK: - Numeric trim controls

struct TrimControls: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        GroupBox {
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    Text("開始").foregroundStyle(.secondary)
                    TimecodeField(
                        key: "in", value: model.inPoint, step: model.frameDuration) { model.setIn($0) }
                    Text(String(format: "%.3f 秒", model.inPoint))
                        .font(.system(.body, design: .monospaced))
                        .frame(width: 96, alignment: .trailing)
                        .foregroundStyle(.secondary)
                    Button("現在位置を開始に (I)") { model.setInToCurrent() }
                }
                GridRow {
                    Text("終了").foregroundStyle(.secondary)
                    TimecodeField(
                        key: "out", value: model.outPoint, step: model.frameDuration) { model.setOut($0) }
                    Text(String(format: "%.3f 秒", model.outPoint))
                        .font(.system(.body, design: .monospaced))
                        .frame(width: 96, alignment: .trailing)
                        .foregroundStyle(.secondary)
                    Button("現在位置を終了に (O)") { model.setOutToCurrent() }
                }
                GridRow {
                    Text("長さ").foregroundStyle(.secondary)
                    Text(TimeFormat.timecode(model.rangeDuration))
                        .font(.system(.body, design: .monospaced))
                        .padding(.leading, 8)
                    Text(String(format: "%.3f 秒", model.rangeDuration))
                        .font(.system(.body, design: .monospaced))
                        .frame(width: 96, alignment: .trailing)
                        .foregroundStyle(.secondary)
                    Button("範囲をリセット") { model.resetRange() }
                }
            }
            .padding(6)
        } label: {
            Label("トリム範囲（時:分:秒）", systemImage: "scissors")
        }
        .disabled(model.asset == nil)
    }
}

/// Time entry as HH:MM:SS.mmm. Also accepts "1:23.5", "83.5" or "1h2m3s".
struct TimecodeField: View {
    @EnvironmentObject var model: AppModel
    let key: String
    let value: Double
    let step: Double
    let onCommit: (Double) -> Void

    @State private var text = ""
    @FocusState private var focused: Bool

    private var isEdited: Bool { text != TimeFormat.timecode(value) }
    private var isInvalid: Bool { focused && TimeFormat.parse(text) == nil }

    var body: some View {
        HStack(spacing: 2) {
            TextField("00:00:00.000", text: $text)
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.trailing)
                .font(.system(.body, design: .monospaced))
                .foregroundStyle(isInvalid ? Color.red : Color.primary)
                .frame(width: 124)
                .focused($focused)
                .onSubmit {
                    commit()
                    focused = false   // so Space, I, O and the arrow keys work again
                }
                .onExitCommand {
                    revert()
                    focused = false
                }
                .help("時:分:秒 で入力します（例 1:23.5 / 83.5 / 1h2m3s）。Enter で確定、Esc で取り消し")
            Stepper("", onIncrement: { nudge(1) }, onDecrement: { nudge(-1) })
                .labelsHidden()
                .help("1 フレームずつ調整")
        }
        .onAppear(perform: revert)
        .onChange(of: value) { _, _ in revert() }
        .onChange(of: text) { _, _ in
            model.setPendingEdit(key, focused && isEdited ? commit : nil)
        }
        .onChange(of: focused) { _, now in if !now { commit() } }
    }

    private func commit() {
        model.setPendingEdit(key, nil)
        if isEdited, let t = TimeFormat.parse(text) { onCommit(t) }
        revertLater()
    }

    private func nudge(_ direction: Double) {
        let base = isEdited ? (TimeFormat.parse(text) ?? value) : value
        model.setPendingEdit(key, nil)
        onCommit(base + direction * step)
        revertLater()
    }

    private func revert() {
        text = TimeFormat.timecode(value)
        model.setPendingEdit(key, nil)
    }

    /// Shows the accepted (possibly clamped) value even when it did not change.
    private func revertLater() {
        let current = key == "in" ? { model.inPoint } : { model.outPoint }
        DispatchQueue.main.async { text = TimeFormat.timecode(current()) }
    }
}
