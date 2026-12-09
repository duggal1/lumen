import Foundation
import LumenCore
import LumenProject

enum SpeedRamps {
    static func plan(events: [InputEvent], vad: [ClosedRange<Double>], tm: TimeMap, audio: AudioPlan, backing: Double,
                     activity: [ActivityPoint] = [], busy: [ClosedRange<Double>] = []) -> [SpeedRamp] {
        let minIdle = max(audio.speedRampMinIdle, 1.0)
        var act: [Double] = [tm.trimStart]
        var lx = -1e6, ly = -1e6
        for e in events {
            switch e.kind {
            case .move, .drag:
                if hypot(Double(e.x) - lx, Double(e.y) - ly) > 2 * backing { act.append(e.t); lx = Double(e.x); ly = Double(e.y) }
            default: act.append(e.t)
            }
        }
        for point in activity where point.t.isFinite { act.append(point.t) }
        for c in tm.cuts { act.append(c.start); act.append(c.end) }       // a ramp never spans a cut
        // F2: visibly changing content is never sped through as "idle".
        for span in busy {
            act.append(span.lowerBound); act.append(span.upperBound)
        }
        act.append(tm.trimEnd)
        act = act.filter { $0 >= tm.trimStart && $0 <= tm.trimEnd }.sorted()
        var out: [SpeedRamp] = []
        guard act.count > 1 else { return out }
        for i in 0..<(act.count - 1) {
            let a = act[i], b = act[i + 1]
            guard b - a >= minIdle, !tm.isCut((a + b) / 2) else { continue }
            if vad.contains(where: { $0.upperBound > a && $0.lowerBound < b }) { continue }
            if busy.contains(where: { $0.upperBound > a && $0.lowerBound < b }) { continue }
            let speed = min(audio.speedRampMaxSpeed, (b - a) / 0.8)
            if speed >= 1.5 {
                let start = a + 0.25, end = b - 0.25
                var ramp = SpeedRamp(start: start, end: end, speed: speed)
                ramp.id = ZoomPlanner.stableID(start, end)
                out.append(ramp)
            }
        }
        return out
    }
}

/// Chooses framing and source-time scenes; the solver owns camera motion.
///
/// The planner is attention-first. Every input (click, typing burst, visual
/// change) is an intent with a position, a rect and a time. The
/// intents are grouped into scenes. Pointer-led scenes carry a follow path so
/// the camera can glide with the pointer; a typing burst is framed whole on
/// its resolved field and deliberately carries no follow path.
enum ZoomPlanner {
    struct PathPoint { var t: Double; var p: SIMD2<Double> }
    typealias FollowPoint = PathPoint
    struct ZoomPlan {
        var segments: [ZoomSegment] = []
        var follow: [UUID: [FollowPoint]] = [:]
        /// Intent kinds by segment id, so the camera solver can tell a typing
        /// shot (stable target) from a follow shot.
        var kinds: [UUID: IntentKind] = [:]
        var protectedVisual: Set<UUID> = []
    }
    enum IntentKind { case click, typing, visual, marker, dialog }
    struct Intent {
        var kind: IntentKind
        var t: Double, tEnd: Double            // source seconds
        var x: Double, y: Double               // click pixel, or resolved field centre (source px)
        var rect: CGRect? = nil                // click: verified AX element; typing: the field
        var preferredScale: Double? = nil
        /// Rect to frame as a whole, independent of the scale-only `rect`.
        /// Set for marker beats, for clicks centred on their control, and for
        /// the resolved text field of a typing burst.
        var frameRect: CGRect? = nil
        var visualSubjectID: Int? = nil
        var sustainedVisual = false
        var visualActionTime: Double? = nil
        var visualEnd: Double? = nil
        /// Click-cluster identity from ZoomSuggestionEngine (same kept
        /// interval, gap-from-release <= 2.5 s, spatial split applied).
        /// Nil for non-click intents and clicks the engine did not cluster.
        var clusterID: Int? = nil
        var clusterRelease: Double? = nil
    }
    private struct Open {
        var start: Double, scale: Double, c: SIMD2<Double>
        var path: [FollowPoint] = []
        var kind: IntentKind = .click
        var frameRect: CGRect? = nil
        var visualSubjectID: Int? = nil
        var visualEnd: Double? = nil
        var clusterID: Int? = nil
        var clusterRelease: Double? = nil
    }

    /// Same source-time window -> same id across replans.
    static func stableID(_ s: Double, _ e: Double) -> UUID {
        func h(_ v: UInt64) -> String {
            let x = String(v, radix: 16, uppercase: true)
            return String(repeating: "0", count: max(16 - x.count, 0)) + x
        }
        let f = h(s.bitPattern) + h(e.bitPattern)
        func sl(_ o: Int, _ n: Int) -> String {
            String(f[f.index(f.startIndex, offsetBy: o)..<f.index(f.startIndex, offsetBy: o + n)])
        }
        return UUID(uuidString: "\(sl(0, 8))-\(sl(8, 4))-\(sl(12, 4))-\(sl(16, 4))-\(sl(20, 12))")!
    }

    /// AX coordinates are in captured source pixels. A stale frame or a large
    /// parent container can pull the camera hundreds of pixels off target.
    static func usableAX(_ frame: AXFrame, x: Double, y: Double, width: Double,
                         height: Double, backing: Double) -> Bool {
        let slack = 8 * backing
        return frame.x.isFinite && frame.y.isFinite &&
            frame.w.isFinite && frame.h.isFinite &&
            frame.w >= 8 * backing && frame.h >= 8 * backing &&
            frame.w <= 0.28 * width && frame.h <= 0.28 * height &&
            x >= frame.x - slack && x <= frame.x + frame.w + slack &&
            y >= frame.y - slack && y <= frame.y + frame.h + slack &&
            frame.x + frame.w > 0 && frame.y + frame.h > 0 &&
            frame.x < width && frame.y < height
    }

    /// Typing framing lives in `TypingFocus`. One resolved field, one shot,
    /// starting on the first keystroke — no caret follow, no synthetic anchor.

    /// A marker rect that describes a dialog/panel rather than a control. AX
    /// capture emits these when a sheet, dropdown or modal resolves. Kept in one
    /// place so the marker pass and the dialog pass cannot disagree.
    static func isDialogRect(_ r: CGRect, W: Double, H: Double) -> Bool {
        let rect = CGRect(x: r.minX * W, y: r.minY * H, width: r.width * W, height: r.height * H)
        let area = (rect.width * rect.height) / (W * H)
        return area >= 0.08 && rect.width >= 0.15 * W && rect.height >= 0.14 * H &&
               rect.width <= 0.95 * W && rect.height <= 0.95 * H
    }

    /// A resolved, newly appearing window/sheet/panel is a subject in its own
    /// right. `usableAX` deliberately rejects frames larger than 28% of the
    /// screen so a browser window cannot pull a click off target — that same
    /// rejection loses the share sheets, New Tab dropdowns and colour panels
    /// that were being cropped at the frame edge. A dialog is a frame that is
    /// resolved, dialog-sized, has its own sample time, is NOT the element a
    /// click/typing targeted, and has no earlier resolved frame at the same
    /// place (it just appeared). Explicit capture markers are authoritative.
    static func dialogIntents(ax: [AXFrame], events: [InputEvent], markers: [DirectorMarker],
                              tm: TimeMap, W: Double, H: Double) -> [Intent] {
        var out: [Intent] = []
        for m in markers {
            guard let r = m.rect, isDialogRect(r, W: W, H: H),
                  m.start.isFinite, m.start >= tm.trimStart, m.start <= tm.trimEnd else { continue }
            let rect = CGRect(x: r.minX * W, y: r.minY * H, width: r.width * W, height: r.height * H)
            out.append(Intent(kind: .dialog, t: m.start, tEnd: max(m.end, m.start + 0.4),
                              x: rect.midX, y: rect.midY, frameRect: rect))
        }
        // Agent 3 publishes a resolved dialog/new-window frame into the click
        // event's own AX slot, labelled `window|<role>|<subrole>|<title>`.
        // That label is authoritative even though a click references the frame:
        // the click opened the dialog, it did not target a control inside it.
        for (i, f) in ax.enumerated() where f.label?.hasPrefix("window|") == true {
            guard f.x.isFinite, f.y.isFinite, f.w.isFinite, f.h.isFinite,
                  f.w > 1, f.h > 1 else { continue }
            let rect = CGRect(x: f.x, y: f.y, width: f.w, height: f.h)
            let area = (rect.width * rect.height) / (W * H)
            guard area >= 0.02, rect.width >= 0.08 * W, rect.height >= 0.08 * H,
                  rect.width <= 0.95 * W, rect.height <= 0.95 * H else { continue }
            guard let rt = events.first(where: { $0.kind == .down && $0.axFrameIndex == UInt32(i + 1) })?.t else { continue }
            guard rt.isFinite, rt >= tm.trimStart, rt <= tm.trimEnd else { continue }
            if out.contains(where: { di in
                abs(di.t - rt) < 0.35 && di.frameRect.map { dr in
                    abs(dr.midX - rect.midX) < 0.04 * W && abs(dr.midY - rect.midY) < 0.04 * H
                } ?? false
            }) { continue }
            out.append(Intent(kind: .dialog, t: rt, tEnd: rt + 0.6,
                              x: rect.midX, y: rect.midY, frameRect: rect))
        }
        return out.sorted { $0.t < $1.t }
    }

    /// Pointer paths are continuous: a cursor crossing the screen is one
    /// glide, not a hold followed by a jump. Catmull-Rom keeps velocity
    /// through every recorded point, so the camera does not stop at each
    /// click on its way to the next one. Typing no longer carries a follow
    /// path — its field is framed whole, as a steady target.
    private static func smoothFollow(_ pts: [FollowPoint]) -> [FollowPoint] {
        guard pts.count >= 2 else { return pts }
        let sorted = pts.sorted { $0.t < $1.t }
        let t0 = sorted.first!.t, t1 = sorted.last!.t
        let dt = 1.0 / 60
        let n = max(Int((t1 - t0) / dt) + 1, 2)
        var xs: [Double] = [], ys: [Double] = []
        xs.reserveCapacity(n); ys.reserveCapacity(n)
        var j = 0
        for i in 0..<n {
            let t = t0 + Double(i) * dt
            while j + 1 < sorted.count, sorted[j + 1].t <= t { j += 1 }
            let a = sorted[j]
            if j + 1 < sorted.count, t > a.t {
                let b = sorted[j + 1]
                let u = clamp((t - a.t) / max(b.t - a.t, 1e-6), 0, 1)
                let point = a.p + (b.p - a.p) * (u * u * (3 - 2 * u))
                xs.append(point.x)
                ys.append(point.y)
            } else {
                xs.append(a.p.x); ys.append(a.p.y)
            }
        }
        xs = zeroPhaseSmooth(xs, omega: 7, dt: dt)
        ys = zeroPhaseSmooth(ys, omega: 7, dt: dt)
        return (0..<n).map { FollowPoint(t: t0 + Double($0) * dt, p: SIMD2(xs[$0], ys[$0])) }
    }

    /// Normalised bounding-box diagonal of a follow path. A static path is a
    /// fixed target, not a follow target.
    static func pathExtent(_ pts: [FollowPoint]) -> Double {
        guard let first = pts.first else { return 0 }
        var lo = first.p, hi = first.p
        for p in pts { lo = SIMD2(min(lo.x, p.p.x), min(lo.y, p.p.y)); hi = SIMD2(max(hi.x, p.p.x), max(hi.y, p.p.y)) }
        return hypot(hi.x - lo.x, hi.y - lo.y)
    }

    // MARK: Plan

    /// Segments only — the old signature, kept for callers that do not need
    /// the continuous follow paths.
    static func planSegments(events: [InputEvent], ax: [AXFrame], typing: [TypingTrace], activity: [ActivityPoint],
                             src: SourceInfo, p: CameraParams, tm: TimeMap, avoid: [ClosedRange<Double>],
                             markers: [DirectorMarker] = [], crop: ViewportCropTrack? = nil,
                             canvasAspect: Double? = nil) -> [ZoomSegment] {
        plan(events: events, ax: ax, typing: typing, activity: activity, src: src, p: p, tm: tm,
             avoid: avoid, markers: markers, crop: crop, canvasAspect: canvasAspect).segments
    }

    static func plan(events: [InputEvent], ax: [AXFrame], typing: [TypingTrace], activity: [ActivityPoint],
                     src: SourceInfo, p: CameraParams, tm: TimeMap, avoid: [ClosedRange<Double>],
                     markers: [DirectorMarker] = [], activityShots: [VisualShot] = [],
                     crop: ViewportCropTrack? = nil, canvasAspect: Double? = nil) -> ZoomPlan {
        let W = Double(src.width), H = Double(src.height), b = max(src.backingScale, 1)
        guard W > 0, H > 0 else { return ZoomPlan() }
        let full = PxRect(x: 0, y: 0, w: W, h: H)
        func activeCrop(_ time: Double) -> PxRect {
            guard let rect = crop?.rect(at: time), rect.isValid else { return full }
            return rect
        }
        func baseView(_ time: Double) -> PxRect {
            CropSpace.baseView(crop: activeCrop(time), aspect: canvasAspect)
        }
        if p.preset == .fixed {
            // maxScale is a hard cap even for the fixed camera: the Zoom-amount
            // slider can exceed Max-zoom, but the exported magnification must
            // never go past what the user capped it at.
            let fixedScale = clamp(p.baseScale, 1.0, clamp(p.maxScale, 1.001, 6.0))
            guard avoid.isEmpty else { return ZoomPlan() }
            let segment = ZoomSegment(id: stableID(tm.trimStart, tm.trimEnd), start: tm.trimStart, end: tm.trimEnd,
                                      scale: fixedScale, focus: .follow, origin: .auto)
            return ZoomPlan(segments: [segment])
        }
        let sorted = events.filter { $0.t.isFinite && $0.t >= tm.trimStart && $0.t < tm.trimEnd }
            .sorted { $0.t < $1.t }
        func ok(_ t: Double) -> Bool { t.isFinite && t >= tm.trimStart && t < tm.trimEnd && !tm.isCut(t) }
        // `maxScale` is a hard cap, not a suggestion: the Inspector's "Max zoom"
        // slider goes down to 1.2×, and quietly clamping the cap up to 1.3×
        // pushed the camera past what the user asked for.
        let hi = clamp(p.maxScale, 1.001, 6.0)
        let lo = clamp(min(p.minScale, hi), 1.001, hi)
        let hold = max(p.hold.isFinite ? p.hold : 0.9, 0.3)
        let gap = max(p.zoomOutGap.isFinite ? p.zoomOutGap : 2.6, hold + 0.5)
        // A camera shot follows one action. Every in-shot intent used to push
        // `last` out, so a dense burst produced one 8-10 s shot. A hard ceiling
        // keeps the return tied to the action instead of to the next click.
        var maxShot = min(2.5, max(1.2, 5 * hold))

        // Input intent takes priority over autonomous visual framing.
        var intents: [Intent] = []
        var lastClick: Intent?
        // Press/release pairing (Recordly press-interval behaviour, adapted
        // to Lumen's stream): a primary down paired with the next primary
        // up before the next primary down releases at the up time; an
        // unpaired down is a pulse releasing at itself. Lumen must NOT
        // adopt Recordly's held-to-recording-end rule for known-button
        // downs: every Lumen down carries button 0, so legacy pulse-only
        // streams would become hold-to-end zooms.
        var releaseByDownIndex: [Int: Double] = [:]
        for (i, e) in sorted.enumerated() where e.kind == .down && e.button == 0 {
            var release = e.t
            for next in sorted[(i + 1)...] {
                if next.kind == .down && next.button == 0 { break }
                if next.kind == .up && next.button == 0 && next.t.isFinite && next.t >= e.t {
                    release = next.t
                    break
                }
            }
            releaseByDownIndex[i] = release
        }
        for (eventIndex, e) in sorted.enumerated() where e.kind == .down && e.button == 0 && e.flags & 0x14 == 0 && ok(e.t) {
            let x = Double(e.x), y = Double(e.y)
            guard x >= 0, x <= W, y >= 0, y <= H else { continue }
            if let l = lastClick, e.t - l.t < 0.6, hypot(x - l.x, y - l.y) < 24 * b { continue }   // double-click = one intent
            var rect: CGRect?
            if e.axFrameIndex > 0, Int(e.axFrameIndex) <= ax.count {
                let f = ax[Int(e.axFrameIndex) - 1]
                let r = CGRect(x: f.x, y: f.y, width: f.w, height: f.h)
                if usableAX(f, x: x, y: y, width: W, height: H, backing: b) {
                    rect = r
                } else {
                    // usableAX rejects frames over 28% of the screen so a
                    // browser window cannot pull a click off target. That is a
                    // focus rule, not a reason to throw away honest evidence
                    // about how large the clicked surface was. Use it for
                    // scale only; the camera centre stays on the exact click.
                    let slack = 8 * b
                    if f.x.isFinite, f.y.isFinite, f.w.isFinite, f.h.isFinite,
                       f.w >= 8 * b, f.h >= 8 * b, f.w <= 0.95 * W, f.h <= 0.95 * H,
                       x >= f.x - slack, x <= f.x + f.w + slack,
                       y >= f.y - slack, y <= f.y + f.h + slack {
                        rect = r
                    }
                }
            }
            // Frame the whole control only when the click is close to its
            // centre. A click far off-centre keeps its exact pixel target —
            // the recorded click is the more precise evidence there.
            var frameRect: CGRect?
            if let r = rect {
                let centre = SIMD2(Double(r.midX), Double(r.midY))
                let halfRect = SIMD2(Double(r.width), Double(r.height)) / 2
                if halfRect.x > 0, halfRect.y > 0,
                   abs(x - centre.x) <= halfRect.x * 0.25,
                   abs(y - centre.y) <= halfRect.y * 0.25,
                   r.width <= W * 0.6, r.height <= H * 0.6 {
                    frameRect = r
                }
            }
            let i = Intent(kind: .click, t: e.t, tEnd: releaseByDownIndex[eventIndex] ?? e.t, x: x, y: y, rect: rect, frameRect: frameRect)
            intents.append(i); lastClick = i
        }
        // Click-cluster timing authority (ZoomSuggestionEngine port):
        // stamp cluster identity/release onto click intents. Kept
        // intervals of the TimeMap become identity clips in SOURCE time
        // (segments are stored in source seconds; on the edited/output
        // timeline the same engine yields 1 s-lead-in blocks — see
        // PlannerZoomSuggestions.swift). Manual zooms (`avoid`) are
        // reserved spans: overlapping clusters get no stamp here and
        // are still dropped by the final avoid filter (§5.4 supremacy).
        do {
            var keptIntervals: [(start: Double, end: Double)] = []
            var cursor = tm.trimStart
            for cut in tm.cuts.sorted(by: { $0.start < $1.start }) where cut.end > cut.start {
                if cut.start > cursor { keptIntervals.append((cursor, min(cut.start, tm.trimEnd))) }
                cursor = max(cursor, cut.end)
            }
            if cursor < tm.trimEnd { keptIntervals.append((cursor, tm.trimEnd)) }
            if keptIntervals.isEmpty { keptIntervals = [(tm.trimStart, tm.trimEnd)] }
            let clips = keptIntervals.map {
                ZoomSuggestionClip(timelineStart: $0.start, timelineEnd: $0.end, sourceStart: $0.start, sourceEnd: $0.end)
            }
            let engineClicks = intents.filter { $0.kind == .click }.map {
                ZoomSuggestionClick(center: $0.t, release: max($0.tEnd, $0.t),
                                    focusX: W > 0 ? $0.x / W : 0.5, focusY: H > 0 ? $0.y / H : 0.5)
            }
            let clustered = ZoomSuggestionEngine.suggest(
                clicks: engineClicks, clips: clips, totalTimeline: tm.trimEnd,
                reservedSpans: avoid.map { (start: $0.lowerBound, end: $0.upperBound) },
                entry: p.leadIn, hold: hold, exit: p.tail,
                telemetrySampleCount: max(sorted.count, engineClicks.count),
                spatialSplit: 0.35)
            if clustered.status == .ok {
                for i in intents.indices where intents[i].kind == .click {
                    let t = intents[i].t
                    if let hit = clustered.suggestions.firstIndex(where: {
                        t >= $0.firstClick - 1e-6 && t <= $0.lastClick + 1e-6
                    }) {
                        intents[i].clusterID = hit
                        intents[i].clusterRelease = clustered.suggestions[hit].release
                    }
                }
            }
        }
        // One resolved field = one shot, beginning on the first keystroke.
        // Built entirely in TypingFocus; no caret follow and no last-click
        // invention (that synthesis is what produced the 2.0x block cascade).
        let typingIntents = TypingFocus.intents(events: sorted, ax: ax, traces: typing,
                                                W: W, H: H, b: b, timeMap: tm)
        // Clicking into a field immediately before typing is one subject, not
        // two shots competing for ownership of the first keystroke.
        for field in typingIntents {
            if let rect = field.frameRect,
               let index = intents.lastIndex(where: { click in
                   click.kind == .click && click.t <= field.t && field.t - click.t <= 0.6 &&
                   rect.contains(CGPoint(x: click.x, y: click.y))
               }) {
                // Do not backdate typing evidence to the entry click.
                intents.remove(at: index)
            }
            intents.append(field)
        }
        // Marker beats are explicit intent. An agent step carries the rect of
        // the thing it was about; a plain marker inherits the nearest recent
        // click as its location. Never invent a location from nothing.
        for m in markers where ok(m.start) {
            // Panel-sized markers are dialogs, handled as their own subject.
            if let r = m.rect, isDialogRect(r, W: W, H: H) { continue }
            var x = 0.0, y = 0.0, frame: CGRect?
            if let r = m.rect, r.width >= 0.005, r.height >= 0.005 {
                x = r.midX * W; y = r.midY * H
                frame = CGRect(x: r.minX * W, y: r.minY * H, width: r.width * W, height: r.height * H)
            } else if let e = sorted.last(where: { ev in
                ev.t <= m.start && m.start - ev.t <= 1.2 &&
                    ev.kind == .down && ev.button == 0
            }) {
                x = Double(e.x); y = Double(e.y)
            } else { continue }
            intents.append(Intent(kind: .marker, t: m.start,
                                  tEnd: max(m.end, m.start + 0.4),
                                  x: x, y: y, frameRect: frame))
        }
        intents += dialogIntents(ax: ax, events: sorted, markers: markers, tm: tm, W: W, H: H)
        // Visual-activity shots (plan §5.3 exceed-click-only): the grid
        // builder's shots were previously accepted by this signature and
        // silently discarded. Feed them through VisualAutofocus (which
        // arbitrates against explicit input) and, as a HARD hover rule,
        // drop any visual intent with no corroborating action whose
        // subject is hover-associated at its start. Hover alone never
        // creates a zoom; corroborated (actionTime) shots keep the
        // builder's verdict. Legacy ActivityPoint streams take the
        // conservative VisualZoom path only when no grid shots exist.
        if !activityShots.isEmpty {
            var visual = VisualAutofocus.intents(shots: activityShots, input: intents, src: src, tm: tm)
            let inputs = ActivityInputs.make(events: sorted)
            let cw = W / Double(max(ActivityConst.gw, 1)), ch = H / Double(max(ActivityConst.gh, 1))
            visual = visual.filter { intent in
                guard intent.kind == .visual, intent.visualActionTime == nil,
                      let r = intent.rect, r.width > 0, r.height > 0 else { return true }
                let box = CellBox(x0: Int(floor(r.minX / cw)), y0: Int(floor(r.minY / ch)),
                                  x1: max(Int(floor(r.minX / cw)), Int(ceil(r.maxX / cw)) - 1),
                                  y1: max(Int(floor(r.minY / ch)), Int(ceil(r.maxY / ch)) - 1))
                return !inputs.hoverAssociated(at: intent.t, box: box, cw: cw, ch: ch, radius: 2.5)
            }
            intents += visual
        } else if !activity.isEmpty {
            intents += VisualAutofocus.intents(activity, events: sorted, input: intents, src: src, tm: tm)
        }
        // A visible response can refine the action that caused it. Passive
        // motion (notifications, meters, media playback) cannot open a shot.
        // Automatic focus is owned exclusively by explicit interactions. Visual
        // changes may be useful to other analysis consumers, but cannot replace
        // an observed click or launch a camera shot.
        intents = intents.filter { ok($0.t) && $0.tEnd.isFinite && $0.x.isFinite && $0.y.isFinite }
        intents.sort { a, b in
            if a.t != b.t { return a.t < b.t }
            // Deterministic tie order: the subject that opened a dialog is not
            // a competing click at the same instant.
            func rank(_ k: IntentKind) -> Int {
                switch k {
                case .dialog: return 0
                case .typing: return 1
                case .click, .marker: return 2
                case .visual: return 3
                }
            }
            return rank(a.kind) < rank(b.kind)
        }

        // A run of rapid intents is one burst and must not weld into an 8 s
        // shot. Sparse beats are the action itself and may hold longer. The
        // cadence of explicit subjects decides which regime we are in.
        let strongTimes = intents.filter {
            $0.kind == .click || $0.kind == .typing || $0.kind == .marker || $0.kind == .dialog
        }.map(\.t).sorted()
        if strongTimes.count > 1 {
            var minGap = Double.infinity
            for k in 1..<strongTimes.count { minGap = min(minGap, strongTimes[k] - strongTimes[k - 1]) }
            if minGap >= 0.7 { maxShot = 6.5 }
        }

        // ---- 2. scenes ----
        func inside(_ p: SIMD2<Double>, _ c: SIMD2<Double>, _ s: Double, at time: Double, pad: Double = 0.75) -> Bool {
            let view = baseView(time)
            let h = SIMD2(view.w, view.h) / (2 * s) * pad
            return abs(p.x - c.x) <= h.x && abs(p.y - c.y) <= h.y
        }
        func withPoint(_ o: Open, _ t: Double, _ p: SIMD2<Double>) -> Open {
            var r = o
            let n = SIMD2(p.x / W, p.y / H)
            if r.path.isEmpty || t - r.path[r.path.count - 1].t > 1.0 / 60 || hypot(n.x - r.path[r.path.count - 1].p.x, n.y - r.path[r.path.count - 1].p.y) > 1e-4 {
                r.path.append(FollowPoint(t: t, p: n))
            }
            return r
        }
        var shots: [ZoomSegment] = []
        var followPaths: [UUID: [FollowPoint]] = [:]
        var kinds: [UUID: IntentKind] = [:]
        var protectedVisual: Set<UUID> = []
        var centers: [UUID: SIMD2<Double>] = [:]
        var cur: Open?
        var shotCap = maxShot                     // effective ceiling for the open shot
        var last = 0.0
        var prevScale: Double?

        func close(at end: Double) {
            guard let o = cur else { return }
            cur = nil
            let cutStart = tm.cuts.lazy.filter { $0.start > o.start }.map(\.start).min() ?? .infinity
            let e = min(end, o.start + shotCap, tm.trimEnd, o.visualEnd ?? .infinity, cutStart)
            guard e - o.start > 0.02, o.scale > 1.001 else { return }
            let id = stableID(o.start, e)
            var path = o.path.filter { $0.t >= o.start - 1e-6 && $0.t <= e + 1e-6 }
            if path.isEmpty || path[0].t > o.start + 0.05 {
                path.insert(FollowPoint(t: o.start, p: SIMD2(o.c.x / W, o.c.y / H)), at: 0)
            }
            let focus: Focus
            let maxFrac = o.kind == .dialog || o.kind == .typing ? 0.95 : 0.6
            if let r = o.frameRect, r.width >= 8, r.height >= 6,
               r.width <= W * maxFrac, r.height <= H * maxFrac {
                // A marked control, resolved field or whole dialog is the
                // subject itself; framing its full rect keeps it unclipped.
                focus = .element(x: r.minX / W, y: r.minY / H, w: r.width / W, h: r.height / H)
            } else if path.count >= 2, pathExtent(path) > 0.008 {
                focus = .follow
                followPaths[id] = path
            } else {
                focus = .fixed(x: o.c.x / W, y: o.c.y / H)
            }
            kinds[id] = o.kind
            if o.kind == .visual, o.visualEnd != nil { protectedVisual.insert(id) }
            centers[id] = o.c
            shots.append(ZoomSegment(id: id, start: o.start, end: e, scale: o.scale, focus: focus, origin: .auto))
        }

        /// Fit the subject with breathing room, then lower the ceiling for
        /// subjects that already fill much of the screen. Only a genuinely
        /// small control reaches the user's maxScale; a panel or dialog gets a
        /// gentle move that leaves the whole thing inside the frame.
        func adaptiveScale(_ r: CGRect, at time: Double, marginW: Double = 2.0, marginH: Double = 2.0) -> Double {
            let view = baseView(time)
            let rw = max(r.width, 1), rh = max(r.height, 1)
            let fit = min(view.w / (rw * marginW), view.h / (rh * marginH))
            let span = clamp(max(rw / view.w, rh / view.h), 0, 1)
            let ceiling = clamp(hi * (1 - 0.45 * span), lo, hi)
            // A minimum depth is a preference, not permission to cut off the subject.
            return min(clamp(ceiling, lo, hi), max(1, fit))
        }

        func chooseScale(_ i: Intent, prev: Double?) -> Double {
            var s: Double
            switch i.kind {
            case .visual:
                guard let scale = i.preferredScale, scale.isFinite else { return 1 }
                return min(scale, hi)
            case .dialog:
                guard let r = i.frameRect ?? i.rect, r.width > 1, r.height > 1 else { return 1 }
                // Frame the entire dialog, not a slice of it. The margin is
                // tighter than a control's so a sheet still reads as close.
                s = adaptiveScale(r, at: i.t, marginW: 1.18, marginH: 1.18)
            case .click, .typing, .marker:
                if let r = i.frameRect, r.width > 1, r.height > 1 {
                    // Only a resolved subject rectangle controls depth. A broad
                    // popup around an explicit click is not the clicked target.
                    // The whole field is the subject of a typing shot; the
                    // camera does not move during it, so every caret position
                    // inside the field must stay in the viewport.
                    let typing = i.kind == .typing
                    // One margin, applied once. Typing frames the resolved
                    // field at the activity padFraction convention; the old
                    // 2.4/2.8 branch re-margined a rect that was already the
                    // subject and rejected common typing targets.
                    s = adaptiveScale(r, at: i.t, marginW: typing ? 1.35 : 2.0,
                                      marginH: typing ? 1.35 : 2.0)
                } else {
                    // No resolved rect: keep the configured feel, but do not
                    // blindly hit the cap when a preset's base asks for more.
                    s = clamp(min(p.baseScale, hi * 0.92), lo, hi)
                }
                // Edge containment belongs to camera geometry, not zoom depth.
            }
            guard s > 1.001 else { return 1 }
            // Only merge genuinely identical subjects. Snapping to the previous
            // scale across different sizes is what made every shot read "2.0x".
            if i.frameRect == nil, i.rect == nil, let prev, prev > 1.001, abs(log(s / prev)) < log(1.03) { return clamp(prev, lo, hi) }
            return s
        }

        // Cluster nearby presses around their first subject. A new field,
        // marker, or distant click gets its own shot and cuts the previous hold.
        for intent in intents {
            let anchor = SIMD2(intent.x, intent.y)
            let active = activeCrop(intent.t)
            guard active.contains(anchor.x, anchor.y) else { continue }
            if let rect = intent.frameRect,
               !(active.contains(rect.minX, rect.minY) && active.contains(rect.maxX, rect.maxY)) { continue }
            if let open = cur {
                let near = inside(anchor, open.c, open.scale, at: intent.t, pad: 0.55)
                let sameResponse = open.kind == .visual && intent.kind == .visual &&
                    open.visualSubjectID == intent.visualSubjectID
                let sameClicks = open.kind == .click && intent.kind == .click && near
                // Same suggestion-engine cluster (gap-from-release <= 2.5 s):
                // merge-eligible even when the release-extended hold made
                // the raw click gap exceed the legacy window.
                let sameCluster = open.kind == .click && intent.kind == .click && near &&
                    open.clusterID != nil && open.clusterID == intent.clusterID
                if (sameClicks || sameResponse), sameCluster || intent.t - last <= min(2.5, gap),
                   !tm.cuts.contains(where: { $0.start < intent.t && $0.end > last }),
                   intent.t < open.start + shotCap, intent.t < (open.visualEnd ?? .infinity) {
                    last = max(last, intent.tEnd, intent.clusterRelease ?? intent.tEnd)
                    if sameResponse { cur = withPoint(open, intent.t, anchor) }
                    continue
                }
                if open.kind == .dialog && intent.kind == .click &&
                    intent.t <= last && open.frameRect?.contains(CGPoint(x: anchor.x, y: anchor.y)) == true { continue }
                if open.kind == .typing && intent.kind == .click &&
                    intent.t <= last && near { continue }
                close(at: min(intent.t, last + hold))
            }
            let scale = chooseScale(intent, prev: prevScale)
            guard scale > 1.001 else { continue }
            shotCap = intent.kind == .typing || intent.sustainedVisual
                ? max(maxShot, intent.tEnd - intent.t + hold) : maxShot
            let scene = Open(start: intent.t, scale: scale, c: anchor,
                             kind: intent.kind, frameRect: intent.frameRect,
                             visualSubjectID: intent.visualSubjectID, visualEnd: intent.visualEnd,
                             clusterID: intent.clusterID, clusterRelease: intent.clusterRelease)
            cur = withPoint(scene, intent.t, anchor)
            last = intent.tEnd
            prevScale = scale
        }
        close(at: min(last + hold, tm.trimEnd))

        // ---- 3. cursor paths ----
        let drags = sorted.filter { $0.kind == .drag && $0.x.isFinite && $0.y.isFinite && !tm.isCut($0.t) }
        var dragStart = 0
        for i in shots.indices {
            let kind = kinds[shots[i].id] ?? .click
            let s = shots[i]
            if kind == .visual {
                if let path = followPaths[s.id] { followPaths[s.id] = smoothFollow(path) }
                continue
            }
            guard kind == .click else { continue }
            let c = centers[s.id] ?? SIMD2(s.focusX * W, s.focusY * H)
            var path = followPaths[s.id] ?? []
            while dragStart < drags.count, drags[dragStart].t < s.start { dragStart += 1 }
            var k = dragStart
            while k < drags.count, drags[k].t <= s.end {
                let p = SIMD2(Double(drags[k].x), Double(drags[k].y))
                if p.x >= 0, p.x <= W, p.y >= 0, p.y <= H, inside(p, c, s.scale, at: drags[k].t) {
                    if path.isEmpty {
                        path.append(FollowPoint(t: s.start, p: SIMD2(c.x / W, c.y / H)))
                    }
                    path.append(FollowPoint(t: drags[k].t, p: SIMD2(p.x / W, p.y / H)))
                }
                k += 1
            }
            guard path.count >= 2 else { continue }
            let cleaned = smoothFollow(path)
            guard cleaned.count >= 2, pathExtent(cleaned) > 0.008 else { continue }
            followPaths[s.id] = cleaned
            shots[i].focus = .follow
        }

        let kept = shots.filter { s in
            !avoid.contains { $0.lowerBound < s.end + p.leadIn && $0.upperBound > s.start - p.leadIn } &&
            tm.output(atSource: s.end) - tm.output(atSource: s.start) > 0.02
        }
        // Only the paths of segments that survived the filter travel on.
        let ids = Set(kept.map(\.id))
        return ZoomPlan(segments: kept, follow: followPaths.filter { ids.contains($0.key) },
                        kinds: kinds.filter { ids.contains($0.key) },
                        protectedVisual: protectedVisual.intersection(ids))
    }

}

private extension ZoomSegment {
    var focusX: Double { if case .fixed(let x, _) = focus { return x }; if case .element(let x, _, let w, _) = focus { return x + w / 2 }; return 0.5 }
    var focusY: Double { if case .fixed(_, let y) = focus { return y }; if case .element(_, let y, _, let h) = focus { return y + h / 2 }; return 0.5 }
}
