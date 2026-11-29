import SwiftUI
import AppKit
import AVFoundation
import LumenCore
import LumenProject
import LumenDirector
import LumenAudio

/// The timeline as five strips on one column lattice. Chrome is flat and 1-bit;
/// hue marks the data role: orange audio, purple zoom, fuchsia clicks, blue
/// clips, green imports, rose cuts.
///
/// The strip is a fixed-size window over the output timeline. Trackpad
/// horizontal scroll pans, command-scroll or pinch zooms around the pointer,
/// and dragging the ruler pans. Playback keeps the head in view.
struct TimelineStrip: View {
    let model: EditorModel
    @State var drag: Drag?
    @State var hoveredZoom: UUID?
    @State var hoveredClip: UUID?
    @State var hoveredCut: UUID?
    @State var hoveredMusic: UUID?
    @State var musicDurations: [UUID: Double] = [:]
    @State var musicWaveforms: [String: MusicWaveform] = [:]
    @State var musicPaths: [UUID: String] = [:]
    @State private var waveformVersions: [String: WaveformSourceVersion] = [:]
    @State var musicDragOrigin: AudioLane?
    @State var hoveredCol: Int?   // event column under the pointer
    @State var scrubCol: Int?     // ghost line column
    @State var zoom: CGFloat = 1  // 1 = the default readable window
    @State var origin: Double = 0 // output second at the strip's left edge
    @State var panning = false
    @State private var eventIndex = StudioTimelineEventIndex()

    struct Drag {
        enum Kind { case seek, move, left, right, reorder, tapMove, pan, pendingStart, pendingEnd, pendingBody, cutStart, cutEnd, clipStart, clipEnd, seam, musicMove, musicLeft, musicRight }
        var kind: Kind; var id: UUID?; var orig: ZoomSegment?; var origClip: TimelineClip?; var origTap: TapIndicator?
        var t0: Double; var o0: Double = 0
        var pending0: PendingCut?

        var isMusic: Bool { switch kind { case .musicMove, .musicLeft, .musicRight: return true; default: return false } }
    }
    struct Marker: Equatable { var t: Double; var kind: String; var isTap: Bool }

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let vp = viewport(width: width)
            VStack(spacing: 0) {
                timelineContent(width: width).frame(height: Lanes.total)
                HStack(spacing: 12) {
                    Text("Timeline").font(AppType.caption).foregroundStyle(StudioInk.secondary)
                    StudioViewportSlider(value: vp.origin, range: 0...max(vp.maxOrigin, 0.001),
                                         label: "Timeline position", enabled: vp.maxOrigin > 0) { value in
                        applyOrigin(value, width: width)
                    }
                    .frame(maxWidth: .infinity)
                    StudioIconButton(icon: "minus.magnifyingglass", label: "Zoom out timeline") {
                        zoomBy(0.8, anchorX: width / 2, width: width)
                    }
                    StudioViewportSlider(value: Double(zoom), range: Double(minZoom(width: width))...12,
                                         label: "Timeline zoom", enabled: true) { value in
                        zoomBy(CGFloat(value) / max(zoom, 0.001), anchorX: width / 2, width: width)
                    }.frame(width: 100)
                    StudioIconButton(icon: "plus.magnifyingglass", label: "Zoom in timeline") {
                        zoomBy(1.25, anchorX: width / 2, width: width)
                    }
                    StudioIconButton(icon: "arrow.left.and.right", label: "Fit timeline") {
                        zoom = minZoom(width: width); origin = 0
                    }
                }.padding(.horizontal, 16).frame(height: 36)
            }
        }
        .frame(height: Lanes.total + 36)
        .background(Color.black)
        .environment(\.colorScheme, .dark)
    }

    private func timelineContent(width: CGFloat) -> some View {
        let vp = viewport(width: width)
        return timelineInteraction(width: width, vp: vp)
            .onChange(of: model.playhead) { _, t in follow(t, width: width) }
            .task(id: musicSignature) { await loadMusicDurations() }
            .onChange(of: model.timelineFitRequest) { _, _ in
                zoom = minZoom(width: width)
                origin = 0
            }
            .onKeyPress("[") { stepClick(direction: -1); return .handled }
            .onKeyPress("]") { stepClick(direction: 1); return .handled }
            .focusable()
            .focusEffectDisabled()
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Timeline")
            .accessibilityHint("Scroll sideways to pan. Pinch or hold Command and scroll to zoom. Drag a zoom segment to move or resize it.")
            .accessibilityValue(eventsSummary())
    }

    private func timelineInteraction(width: CGFloat, vp: Viewport) -> some View {
        timelineLayers(vp)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged {
                    change($0, width)
                    if let kind = drag?.kind {
                        switch kind {
                        case .pan, .move, .reorder, .tapMove, .pendingBody, .musicMove:
                            StudioCursors.closedGrab.set()
                        case .left, .right, .clipStart, .clipEnd, .cutStart, .cutEnd, .pendingStart, .pendingEnd, .musicLeft, .musicRight:
                            StudioCursors.trim.set()
                        default: break
                        }
                    }
                }
                .onEnded { value in
                    if drag?.kind == .pan, !panning, abs(value.translation.width) < 3, abs(value.translation.height) < 3 {
                        model.seek(viewport(width: width).t(atX: value.location.x))
                    }
                    if drag?.kind == .seek { model.endScrub() }
                    if let kind = drag?.kind,
                       kind == .pendingStart || kind == .pendingEnd || kind == .pendingBody {
                        model.commitPendingCut()
                    }
                    drag = nil
                    panning = false
                    setHover(at: value.location, width: width)
                })
            .onDisappear { if drag?.kind == .seek { model.endScrub() } }
            .onContinuousHover { phase in
                switch phase {
                case .active(let point): setHover(at: point, width: width)
                case .ended:
                    hoveredZoom = nil
                    hoveredCol = nil
                    hoveredClip = nil
                    hoveredCut = nil
                    hoveredMusic = nil
                    scrubCol = nil
                    NSCursor.arrow.set()
                }
            }
            .background(TimelineScrollCatcher(
                onScroll: { dx, dy, command in
                    scroll(dx: dx, dy: dy, command: command, width: width)
                },
                onMagnify: { delta, x in
                    zoomBy(exp(delta * 2), anchorX: x, width: width)
                }))
    }

    /// The native pixel instrument is the timeline's surface. Discrete cells are drawn
    /// by `TimelineDitherView`; the lane canvases keep only the
    /// things that carry meaning on top of it: labels, brackets, cuts, head.
    static let dither = true

    private func timelineLayers(_ vp: Viewport) -> some View {
        ZStack {
            TimelineDitherView(snapshot: ditherFrame(vp))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            VStack(spacing: 0) {
                rulerLane(vp)
                clipLane(vp)
                zoomLane(vp)
                eventsLane(vp)
                audioLane(vp)
                musicLane(vp)
            }
            .overlay { threadLayer(vp) }
            .overlay { GhostLine(vp: vp, col: drag == nil ? scrubCol : nil) }
            .overlay { PlayheadLine(model: model, vp: vp) }
            .overlay { pendingLayer(vp) }
            .overlay { seamLayer(vp) }
        }
    }

    /// Builds the renderer's frame from the same model reads the lane canvases
    /// use, in visible-column space, so labels and cells land on one lattice.
    func ditherFrame(_ vp: Viewport) -> TimelineDitherRenderer.Frame {
        typealias Span = TimelineDitherRenderer.Span
        let tl = model.timeline, tm = tl.timeMap
        var lanes = Array(repeating: [Span](), count: 5)
        // Converting NaN/infinity to Int traps. A recovered project can carry
        // one; skip the span instead of taking the whole process down on paint.
        func span(_ a: Double, _ b: Double, _ hue: Int, _ level: Float = 1) -> Span? {
            guard a.isFinite, b.isFinite else { return nil }
            return Span(vp.colFloor(a), vp.colCeil(b), hue, level)
        }

        // 0 — recording strips and clips.
        for segment in tl.recordingSegments {
            if let s = span(segment.outputStart, segment.outputEnd, 0) { lanes[0].append(s) }
        }
        let primary = tl.clips.first?.path
        for clip in tl.clips {
            let imported = primary != nil && clip.path != primary
            if let s = span(clip.start, clip.end, imported ? 1 : 0) { lanes[0].append(s) }
        }

        // 1 — zoom regions.
        for z in tl.zoom {
            let a = tm.output(atSource: z.start), b = tm.output(atSource: z.end)
            guard b > a, let s = span(a, b, 2) else { continue }
            lanes[1].append(s)
        }

        // 2 — typing bursts; clicks are a separate set of tall slats.
        for burst in eventSnapshot().visibleBursts(from: vp.origin, through: vp.origin + vp.visible) {
            if let s = span(burst.start, burst.end, 3, 0.7) { lanes[2].append(s) }
        }

        // 3 — preserve real silence inside recorded spans, not fake media.
        let wave = model.session.waveform
        if !wave.isEmpty {
            for segment in tl.recordingSegments {
                if let s = span(segment.outputStart, segment.outputEnd, 4) { lanes[3].append(s) }
            }
        }

        // 4 — music source excerpts. Amplitudes are real decoded stereo
        // peaks, independent of output gain/ducking (like source clip waveforms).
        var musicPeaks = [Float](repeating: 0, count: vp.cols)
        for lane in musicLanes() {
            let start = lane.placement, end = start + musicDuration(for: lane)
            guard let s = span(start, end, 5),
                  let path = lane.path, let waveform = musicWaveforms[path] else { continue }
            lanes[4].append(s)
            let trim = lane.trimStart ?? 0
            guard trim.isFinite else { continue }
            let lo = max(0, s.col0), hi = min(vp.cols, s.col1)
            guard hi > lo else { continue }
            for col in lo..<hi {
                let a = max(start, vp.time(atCol: col))
                let b = min(end, vp.time(atCol: col + 1))
                musicPeaks[col] = max(musicPeaks[col], waveform.peak(from: trim + a - start, to: trim + b - start))
            }
        }

        var peaks = [Float](repeating: 0, count: vp.cols)
        if !wave.isEmpty {
            for col in 0..<vp.cols {
                let t0 = vp.time(atCol: col), t1 = vp.time(atCol: col + 1)
                peaks[col] = min(1, TimelineGeometry.columnPeak(wave: wave,
                    srcStart: tm.source(atOutput: t0), srcEnd: tm.source(atOutput: t1)))
            }
        }
        let clicks = Set(visibleMarkers(from: vp.origin, through: vp.origin + vp.visible)
            .map { vp.col($0.t) })
        return TimelineDitherRenderer.Frame(
            spans: lanes, peaks: peaks, musicPeaks: musicPeaks, clicks: clicks,
            head: model.playhead.isFinite && model.playhead >= vp.origin && model.playhead <= vp.origin + vp.visible
                ? vp.col(model.playhead) : -1,
            playing: model.isPlaying, reduced: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, dt: 0, t: 0)
    }

    // MARK: - Viewport

    /// 30 seconds is the widest default window: a 5-minute take stays readable
    /// and panning (not crushing) reveals the rest. Short takes fit whole.
    static let defaultWindow: Double = 30

    func viewport(width: CGFloat) -> Viewport {
        let lat = Lattice(width: width)
        let dur = max(model.timeline.timeMap.outputDuration, 0.001)
        let pps = lat.span / CGFloat(min(dur, Self.defaultWindow)) * zoom
        let visible = Double(lat.span / max(pps, 0.001))
        return Viewport(lattice: lat, pps: pps, origin: min(max(origin, 0), max(0, dur - visible)), duration: dur)
    }

    func minZoom(width: CGFloat) -> CGFloat {
        let dur = max(model.timeline.timeMap.outputDuration, 0.001)
        return min(1, CGFloat(Self.defaultWindow / dur))
    }

    func applyOrigin(_ o: Double, width: CGFloat) {
        let vp = viewport(width: width)
        origin = vp.clampOrigin(o)
    }

    /// Trackpad pan. Horizontal wins when both axes are present; a plain
    /// vertical wheel also pans time, which is what a mouse with one wheel
    /// expects over a timeline.
    func scroll(dx: CGFloat, dy: CGFloat, command: Bool, width: CGFloat) {
        let vp = viewport(width: width)
        guard drag == nil, dx.isFinite, dy.isFinite else { return }
        if command {
            zoomBy(exp(-dy * 0.012), anchorX: width / 2, width: width)
            return
        }
        let delta = abs(dx) >= abs(dy) ? dx : dy
        guard abs(delta) > 0.001 else { return }
        applyOrigin(vp.origin - Double(delta / vp.pps), width: width)
    }

    func zoomBy(_ factor: CGFloat, anchorX: CGFloat, width: CGFloat) {
        guard factor.isFinite, factor > 0, anchorX.isFinite, drag == nil else { return }
        let before = viewport(width: width)
        let anchor = min(max(anchorX, before.lattice.x0), before.lattice.x0 + before.span)
        let anchorTime = before.t(atX: anchor)
        let lo = minZoom(width: width)
        zoom = min(max(zoom * factor, lo), 12)
        let after = viewport(width: width)
        let o = anchorTime - Double((anchor - after.lattice.x0) / after.pps)
        applyOrigin(o, width: width)
    }

    /// Keep the head in view while playing: nudge only when it crosses 80% or
    /// leaves the left edge, so the strip does not crawl every frame.
    func follow(_ t: Double, width: CGFloat) {
        guard drag == nil, t.isFinite else { return }
        let vp = viewport(width: width)
        let x = vp.x(t)
        let left = vp.lattice.x0
        let right = left + vp.span * (model.isPlaying ? 0.8 : 1)
        if x > right || x < left {
            applyOrigin(t - vp.visible * 0.2, width: width)
        }
    }

    // MARK: - Shared model reads

    var musicSignature: String {
        musicLanes().map { $0.id.uuidString + ":" + ($0.path ?? "") }.joined(separator: "|")
    }

    /// Refresh source identity off the main actor. A generation that changed
    /// during decode is never installed, even if the lane path is unchanged.
    func loadMusicDurations() async {
        while !Task.isCancelled {
            let lanes = musicLanes()
            let active = Dictionary(lanes.compactMap { lane in
                lane.path.map { (lane.id, $0) }
            }, uniquingKeysWith: { first, _ in first })
            musicPaths = active
            let paths = Set(active.values)
            let versions = await Task.detached(priority: .utility) {
                Dictionary(uniqueKeysWithValues: paths.compactMap { path in
                    (try? WaveformSourceVersion.inspect(URL(fileURLWithPath: path))).map { (path, $0) }
                })
            }.value
            guard !Task.isCancelled, musicPaths == active else { return }
            musicDurations = musicDurations.filter { id, _ in
                guard let path = active[id], let version = versions[path] else { return false }
                return waveformVersions[path] == version
            }
            musicWaveforms = musicWaveforms.filter { path, _ in
                guard let version = versions[path] else { return false }
                return waveformVersions[path] == version
            }
            waveformVersions = versions
            for path in paths.sorted() {
                guard !Task.isCancelled, let version = versions[path] else { continue }
                if musicWaveforms[path] == nil {
                    let result = try? await MusicWaveformCache.shared.waveform(for: version)
                    guard !Task.isCancelled, musicPaths == active, waveformVersions[path] == version else { return }
                    if let result { musicWaveforms[path] = result }
                }
                if let waveform = musicWaveforms[path] {
                    for (id, candidate) in active where candidate == path { musicDurations[id] = waveform.duration }
                }
            }
            // Recheck external file replacements without doing filesystem
            // work in the per-frame SwiftUI body.
            try? await Task.sleep(for: .seconds(2))
        }
    }

    func eventSnapshot() -> StudioTimelineEventIndex.Snapshot {
        // Read the observable timeline before looking at the immutable box
        // revision: SwiftUI must still invalidate when an edit publishes.
        let tl = model.timeline, tm = tl.timeMap
        let revision = model.box.get().1
        return eventIndex.snapshot(owner: ObjectIdentifier(model), revision: revision) {
            var markers: [Marker] = []
            if let d = tl.derived {
                markers += d.clicks.map { Marker(t: $0.t, kind: "Click", isTap: false) }
            }
            markers += tl.overlays.taps.map { Marker(t: tm.output(atSource: $0.t), kind: "Tap", isTap: true) }
            let keys = model.session.input.events
                .filter { $0.kind == .keyDown && $0.t.isFinite && !tm.isCut($0.t) }
                .map { tm.output(atSource: $0.t) }
            return .init(markers: markers, keys: keys)
        }
    }
    func outEvents() -> [Marker] { eventSnapshot().markers }
    func visibleMarkers(from start: Double, through end: Double) -> ArraySlice<Marker> {
        eventSnapshot().visibleMarkers(from: start, through: end)
    }
    func clickCount() -> Int { eventSnapshot().markers.count }
    func eventsSummary() -> String { "\(clickCount()) clicks" }
    func keyOutputs() -> [Double] { eventSnapshot().keys }
    func autoZoomSpansOut() -> [(start: Double, end: Double)] {
        let tm = model.timeline.timeMap
        return model.timeline.zoom.filter { $0.origin == .auto }
            .map { (start: tm.output(atSource: $0.start), end: tm.output(atSource: $0.end)) }
    }
    /// The zoom the pointer is on, else the selected one.
    func focusZoom() -> ZoomSegment? {
        guard let id = hoveredZoom ?? model.selection else { return nil }
        return model.timeline.zoom.first { $0.id == id }
    }
    func focusSpan() -> (start: Double, end: Double)? {
        guard let z = focusZoom() else { return nil }
        let tm = model.timeline.timeMap
        return (start: tm.output(atSource: z.start), end: tm.output(atSource: z.end))
    }

    // MARK: - Overlays

    struct PlayheadLine: View {
        let model: EditorModel
        let vp: TimelineStrip.Viewport
        @Environment(\.displayScale) private var displayScale
        var body: some View {
            // Read both sources in body, not inside Canvas: observation only
            // tracks body reads, and the line must move on seek as well as play.
            let playing = model.isPlaying
            let paused = model.playhead
            TimelineView(.animation(paused: !playing)) { _ in
                Canvas { context, size in
                    let s = displayScale > 0 ? displayScale : 2
                    let t = playing ? model.clock.time(at: HostClock.now()) : paused
                    let x = vp.x(t)
                    guard x >= 0, x <= size.width else { return }
                    let px = (x * s).rounded() / s
                    context.fillCells(Path(CGRect(x: px - 1, y: 4, width: 2, height: size.height - 8)), Tok.text)
                }
            }
            // Restart the display schedule on play/pause; a paused schedule that
            // is merely unpaused can keep its last frame on macOS.
            .id(playing)
            .allowsHitTesting(false)
        }
    }

    /// Ghost scrub line: 1x2 dashes on the lattice column under the pointer.
    struct GhostLine: View {
        let vp: TimelineStrip.Viewport
        let col: Int?
        var body: some View {
            Canvas { c, size in
                guard let col else { return }
                var p = Path()
                var y = TimelineStrip.Lanes.ruler
                while y + 2 <= size.height - 4 {
                    p.addRect(CGRect(x: vp.lattice.x(col: col) + 1, y: y, width: 1, height: 2))
                    y += 4
                }
                c.fillCells(p, Tok.text2)
            }.allowsHitTesting(false)
        }
    }

    /// Cause threads: dotted line from the focused zoom down to the clicks inside it.
    @ViewBuilder func threadLayer(_ vp: Viewport) -> some View {
        Canvas { c, size in
            guard let z = focusZoom() else { return }
            let tm = model.timeline.timeMap
            let zs = tm.output(atSource: z.start), ze = tm.output(atSource: z.end)
            let top = TimelineStrip.Lanes.zoom + TimelineStrip.Lanes.mid + TimelineGeometry.zoomHeights(scale: z.scale).cap / 2
            let bottom = TimelineStrip.Lanes.events + 8
            var p = Path()
            for m in outEvents() where !m.isTap && m.t >= zs && m.t < ze {
                guard m.t >= vp.origin - 0.2, m.t <= vp.origin + vp.visible + 0.2 else { continue }
                let x = vp.x(m.t) + 1
                var y = top + 2
                while y + 2 <= bottom - 2 {
                    p.addRect(CGRect(x: x, y: y, width: 1, height: 2))
                    y += 4
                }
            }
            c.fillCells(p, StripInk.zoom)
        }
        .allowsHitTesting(false)
    }

}


/// A UI-only projection control. It cannot edit the underlying timeline.
private struct StudioViewportSlider: View {
    let value: Double
    let range: ClosedRange<Double>
    let label: String
    let enabled: Bool
    let change: (Double) -> Void
    @GestureState private var dragging = false
    @State private var hovering = false
    var body: some View {
        let unit = (value - range.lowerBound) / max(range.upperBound - range.lowerBound, 0.001)
        GeometryReader { g in
            StudioPixelTrack(unit: unit, emphasized: dragging || hovering)
                .contentShape(Rectangle())
                .onHover { hovering = enabled && $0 }
                .studioGrab(active: dragging, enabled: enabled)
                .gesture(DragGesture(minimumDistance: 0).updating($dragging) { _, state, _ in
                    state = enabled
                }.onChanged { event in
                    guard enabled else { return }
                    change(range.lowerBound + StudioPixelTrack.fraction(event.location.x, width: g.size.width) * (range.upperBound - range.lowerBound))
                })
        }.frame(height: 28).opacity(enabled ? 1 : 0.35)
            .accessibilityRepresentation {
                Slider(value: Binding(get: { value }, set: { next in change(next) }), in: range)
                    .disabled(!enabled).accessibilityLabel(label)
            }
    }
}
