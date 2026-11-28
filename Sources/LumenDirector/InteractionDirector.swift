import Foundation
import LumenCore
import LumenProject

/// Evidence-only shot admission. CameraSolver retains responsibility for motion.
enum InteractionDirector {
    private struct Beat {
        var start: Double, end: Double
        var point: SIMD2<Double>
        var field: CGRect?
        var kind: ZoomPlanner.IntentKind
    }

    static func plan(events: [InputEvent], ax: [AXFrame], src: SourceInfo,
                     p: CameraParams, tm: TimeMap, avoid: [ClosedRange<Double>],
                     markers: [DirectorMarker] = []) -> ZoomPlanner.ZoomPlan {
        let w = Double(src.width), h = Double(src.height)
        guard w > 0, h > 0, tm.trimEnd > tm.trimStart else { return .init() }
        let bounds = CGRect(x: 0, y: 0, width: w, height: h)
        let cap = min(max(p.maxScale.isFinite ? p.maxScale : 2, 1.001), 6)
        let depth = min(max(p.baseScale.isFinite ? p.baseScale : 1.8, 1.001), cap)
        let hold = min(max(p.hold.isFinite ? p.hold : 0.9, 0.35), 2)
        func retained(_ time: Double) -> Bool {
            time.isFinite && time >= tm.trimStart && time < tm.trimEnd && !tm.isCut(time)
        }
        if p.preset == .fixed {
            let id = ZoomPlanner.stableID(tm.trimStart, tm.trimEnd)
            return .init(segments: [ZoomSegment(id: id, start: tm.trimStart, end: tm.trimEnd,
                                               scale: depth, focus: .fixed(x: 0.5, y: 0.5), origin: .auto)])
        }
        let typing = TypingFocus.shots(events: events, ax: ax, traces: [], W: w, H: h,
                                      b: max(src.backingScale, 1), trimStart: tm.trimStart,
                                      trimEnd: tm.trimEnd, cuts: tm.cuts)
        var beats = typing.map { shot in
            Beat(start: shot.t0, end: shot.t1, point: SIMD2(Double(shot.field.midX), Double(shot.field.midY)),
                 field: shot.field, kind: .typing)
        }
        for e in events where e.kind == .down && e.button == 0 && e.flags & 0x14 == 0 && retained(e.t) {
            let point = SIMD2(Double(e.x), Double(e.y))
            guard point.x.isFinite, point.y.isFinite, bounds.contains(CGPoint(x: point.x, y: point.y)) else { continue }
            if let i = beats.firstIndex(where: { $0.kind == .typing && e.t <= $0.start &&
                $0.start - e.t <= 0.5 && $0.field?.contains(CGPoint(x: point.x, y: point.y)) == true }) {
                beats[i].start = e.t
                continue
            }
            beats.append(Beat(start: e.t, end: e.t, point: point, field: nil, kind: .click))
        }
        for m in markers where retained(m.start) && m.end.isFinite {
            guard let rect = m.rect else { continue }
            let r = CGRect(x: rect.minX * w, y: rect.minY * h,
                           width: rect.width * w, height: rect.height * h).intersection(bounds)
            guard !r.isNull, r.width >= 8, r.height >= 6 else { continue }
            beats.append(Beat(start: m.start, end: max(m.start, m.end),
                              point: SIMD2(Double(r.midX), Double(r.midY)), field: r, kind: .marker))
        }
        beats.sort { a, b in
            if a.start != b.start { return a.start < b.start }
            if a.kind == .typing && b.kind != .typing { return true }
            if a.kind != .typing && b.kind == .typing { return false }
            if a.point.x != b.point.x { return a.point.x < b.point.x }
            return a.point.y < b.point.y
        }
        var clusters: [Beat] = []
        for beat in beats {
            if let last = clusters.last, beat.kind == .click, last.kind == .click,
               beat.start - last.end <= 0.85,
               !tm.cuts.contains(where: { $0.start < beat.start && $0.end > last.end }),
               hypot((beat.point.x - last.point.x) / w, (beat.point.y - last.point.y) / h) <= 0.12 {
                clusters[clusters.count - 1].end = max(last.end, beat.end)
            } else if let last = clusters.last, last.kind == .typing, beat.kind == .click,
                      beat.start <= last.end, last.field?.contains(CGPoint(x: beat.point.x, y: beat.point.y)) == true {
                continue
            } else {
                clusters.append(beat)
            }
        }
        var plan = ZoomPlanner.ZoomPlan()
        for (i, beat) in clusters.enumerated() {
            guard retained(beat.start) else { continue }
            var end = min(tm.trimEnd, beat.end + hold)
            if i + 1 < clusters.count { end = min(end, clusters[i + 1].start) }
            if let cut = tm.cuts.filter({ $0.start > beat.start }).map(\.start).min() { end = min(end, cut) }
            guard end - beat.start >= 0.08,
                  tm.output(atSource: end) - tm.output(atSource: beat.start) >= 0.08,
                  !avoid.contains(where: { $0.lowerBound < end && $0.upperBound > beat.start }) else { continue }
            let scale: Double
            let focus: Focus
            if let r = beat.field {
                scale = min(depth, w / max(Double(r.width) * 1.2, 1), h / max(Double(r.height) * 1.2, 1))
                focus = .element(x: Double(r.minX) / w, y: Double(r.minY) / h,
                                 w: Double(r.width) / w, h: Double(r.height) / h)
            } else {
                scale = depth
                focus = .fixed(x: beat.point.x / w, y: beat.point.y / h)
            }
            guard scale > 1.001 else { continue }
            let id = ZoomPlanner.stableID(beat.start, end)
            plan.segments.append(ZoomSegment(id: id, start: beat.start, end: end, scale: scale,
                                             focus: focus, origin: .auto))
            plan.kinds[id] = beat.kind
        }
        return plan
    }
}
