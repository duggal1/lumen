import Foundation
import os
import LumenCore
import LumenProject

/// Key/click times in SOURCE seconds, ascending. Pure input bundle.
/// Ownership: none (built per Director pass). Threading: value, `Sendable`.
public struct CropInputs: Sendable {
    public var keys: [Double]
    public var uiClicks: [Double]
    /// Typing keys fired while browser chrome (omnibox/address/search) held
    /// focus. `nil` means "not classified" (direct construction): the planner
    /// then treats `keys` as chrome keys, preserving legacy callers/tests.
    /// `make` always sets a non-nil value (possibly empty): page typing is
    /// NEVER a chrome key, so page typing can never uncrop.
    public var chromeKeys: [Double]?

    public init(keys: [Double], uiClicks: [Double], chromeKeys: [Double]? = nil) {
        self.keys = keys; self.uiClicks = uiClicks; self.chromeKeys = chromeKeys
    }

    /// Keys usable as chrome-typing evidence by the planner.
    public var effectiveChromeKeys: [Double] { chromeKeys ?? keys }

    /// A UI click is a mouse-down inside the browser window but outside its web
    /// area — i.e. on a tab or the address bar, not in page content.
    public static func make(events: [InputEvent], samples: [ViewportSample]) -> CropInputs {
        make(events: events, samples: samples, ax: [])
    }

    /// Classifies every typing key by causal, fresh evidence only: the latest
    /// viewport sample at or before the key (age <= `maxObservationAge`) with
    /// browser-front + chrome focus, or the key's own AX focus frame centred
    /// inside the browser window but outside the web area. A key with neither
    /// signal is page typing and stays out of `chromeKeys`.
    public static func make(events: [InputEvent], samples: [ViewportSample], ax: [AXFrame]) -> CropInputs {
        var keys: [Double] = [], clicks: [Double] = [], chrome: [Double] = []
        var si = 0
        let samples = samples.filter { $0.t.isFinite }.sorted { $0.t < $1.t }
        for e in events.filter({ $0.t.isFinite }).sorted(by: { $0.t < $1.t }) {
            switch e.kind {
            case .keyDown where e.isTypingKey:
                keys.append(e.t)
                while si + 1 < samples.count && samples[si + 1].t <= e.t { si += 1 }
                var isChrome = false
                if samples.indices.contains(si) {
                    let s = samples[si]
                    if s.t.isFinite, e.t.isFinite, s.t <= e.t,
                       e.t - s.t <= CropPlanner.maxObservationAge, s.front {
                        if s.ui { isChrome = true }
                        if !isChrome, s.webValid, s.window.isValid, s.web.isValid,
                           e.axFrameIndex > 0, Int(e.axFrameIndex) <= ax.count {
                            let f = ax[Int(e.axFrameIndex) - 1]
                            if f.x.isFinite, f.y.isFinite, f.w.isFinite, f.h.isFinite, f.w > 0, f.h > 0 {
                                let cx = f.x + f.w / 2, cy = f.y + f.h / 2
                                // AXFrame coords are source pixels; a focused
                                // field centred in chrome sits inside the
                                // browser window but outside the web area.
                                // A window-level frame (full window) contains
                                // the web area, so it never classifies chrome.
                                if s.window.contains(cx, cy), !s.web.contains(cx, cy) { isChrome = true }
                            }
                        }
                    }
                }
                if isChrome { chrome.append(e.t) }
            case .down:
                while si + 1 < samples.count && samples[si + 1].t <= e.t { si += 1 }
                guard samples.indices.contains(si) else { continue }
                let s = samples[si]
                // Never use a future or expired browser observation to
                // classify an unrelated desktop click as browser chrome.
                if s.t.isFinite, e.t.isFinite, s.t <= e.t,
                   e.t - s.t <= CropPlanner.maxObservationAge,
                   s.front, s.webValid, s.window.isValid, s.web.isValid,
                   s.window.contains(Double(e.x), Double(e.y)),
                   !s.web.contains(Double(e.x), Double(e.y)) {
                    clicks.append(e.t)
                }
            default:
                break
            }
        }
        return CropInputs(keys: keys, uiClicks: clicks, chromeKeys: chrome)
    }
}

/// One projected browser observation. Pure value.
/// Ownership: none. Threading: value, `Sendable`.
public struct ViewportSample: Sendable, Equatable {
    public var t: Double
    public var front: Bool
    public var ui: Bool
    public var webValid: Bool
    public var window: PxRect
    public var web: PxRect

    public init(_ r: ViewportRecord) {
        t = r.t
        front = r.flags.contains(.browserFront)
        ui = r.flags.contains(.uiFocus)
        webValid = r.flags.contains(.webValid)
        window = r.window
        web = r.web
    }
}

/// One crop state transition. Times/durations are SOURCE seconds.
/// Ownership: derived. Threading: value, `Sendable`.
public struct ViewportCropStateChange: Sendable, Equatable {
    public var start: Double
    public var duration: Double
    public var mode: CropMode

    public init(start: Double, duration: Double, mode: CropMode) {
        self.start = start; self.duration = duration; self.mode = mode
    }
}

/// Dense 480 Hz crop rect in source pixels. Immutable; shared with Render and
/// the camera seam. Named `ViewportCropTrack` to avoid colliding with the
/// existing keyframed `LumenProject.CropTrack`.
/// Ownership: derived. Threading: immutable `Sendable`, read on any queue.
public struct ViewportCropTrack: Sendable {
    public let hz: Double
    /// x, y, w, h per tick (source pixels).
    public let rects: [SIMD4<Float>]

    public init(hz: Double, rects: [SIMD4<Float>]) { self.hz = hz; self.rects = rects }

    public func rect(at t: Double) -> PxRect {
        guard !rects.isEmpty else { return PxRect(x: 0, y: 0, w: 0, h: 0) }
        let time = t.isFinite && hz.isFinite && hz > 0 ? t * hz : 0
        let f = min(max(time, 0), Double(rects.count - 1))
        let i = Int(f), j = min(i + 1, rects.count - 1)
        let v = rects[i] + (rects[j] - rects[i]) * Float(f - Double(i))
        return PxRect(x: Double(v.x), y: Double(v.y), w: Double(v.z), h: Double(v.w))
    }
}

/// Changes plus the baked track. Ownership: derived. Threading: value, `Sendable`.
public struct ViewportCropPlan: Sendable {
    public var changes: [ViewportCropStateChange]
    public var track: ViewportCropTrack

    public init(changes: [ViewportCropStateChange], track: ViewportCropTrack) {
        self.changes = changes; self.track = track
    }
}

/// Pure, deterministic crop planner. No wall clock, no randomness, no I/O.
/// Ownership: none. Threading: any queue; each `plan` call is independent.
public enum CropPlanner {
    public static let hz = 480.0
    static let srate = 20.0
    private static let signpost = OSLog(subsystem: "com.lumen.studio", category: "crop")

    struct Run {
        var start: Double; var end: Double; var mode: CropMode
        var expired = false
    }

    struct Smoothed {
        var data: [SIMD4<Double>]                    // .x=x .y=y .z=width .w=height

        func at(_ t: Double) -> PxRect {
            guard !data.isEmpty else { return PxRect(x: 0, y: 0, w: 0, h: 0) }
            let f = min(max((t.isFinite ? t : 0) * CropPlanner.srate, 0), Double(data.count - 1))
            let i = Int(f), j = min(i + 1, data.count - 1)
            let v = data[i] + (data[j] - data[i]) * (f - Double(i))
            return PxRect(x: v.x, y: v.y, w: v.z, h: v.w)
        }
    }

    public static func plan(samples: [ViewportSample], inputs: CropInputs, duration: Double,
                            source: PxRect, settings s: CropSettings) -> ViewportCropPlan {
        os_signpost(.begin, log: signpost, name: "crop.plan")
        defer { os_signpost(.end, log: signpost, name: "crop.plan") }
        // Reject corrupt or out-of-source evidence before building the dense
        // track. Keep deterministic order for equal timestamps.
        let samples = samples.enumerated().filter { $0.element.t.isFinite && $0.element.t >= 0 && $0.element.t <= duration }
            .sorted { a, b in a.element.t == b.element.t ? a.offset < b.offset : a.element.t < b.element.t }
            .map(\.element)
        guard s.enabled, samples.count >= 2, samples.contains(where: { $0.front && $0.webValid && $0.web.isValid }),
              source.isValid, duration.isFinite, duration > 0.5,
              duration * hz <= 10_368_000 else {
            let full = SIMD4<Float>(Float(source.x), Float(source.y), Float(source.w), Float(source.h))
            return ViewportCropPlan(
                changes: [.init(start: 0, duration: 0, mode: .full)],
                track: ViewportCropTrack(hz: hz, rects: [full]))
        }
        let n = Int((duration * hz).rounded(.up)) + 1
        let web = series(samples, duration, source, sigma: s.trackSigma) { $0.webValid ? $0.web : nil }
        var runs = baseRuns(samples, s, duration)
        mergeShortRuns(&runs, s.minDwell)
        let spans = uncropSpans(samples, inputs, s, duration)
        let changes = changeList(runs, spans, s, duration)

        // Unlike a generic intersection, a camera crop must be nonempty
        // AND fully contained. Disjoint or subpixel evidence cannot select a
        // fictitious 1px region outside the recorded display.
        func contained(_ r: PxRect) -> PxRect {
            guard r.isValid else { return source }
            let x = max(r.x, source.x), y = max(r.y, source.y)
            let right = min(r.maxX, source.maxX), bottom = min(r.maxY, source.maxY)
            guard right - x >= 1, bottom - y >= 1 else { return source }
            return PxRect(x: x, y: y, w: right - x, h: bottom - y)
        }
        func rect(_ m: CropMode, _ t: Double) -> PxRect {
            switch m {
            case .full: return source
            case .content:
                // Layout fits the card to this page. Expanding the source rect
                // to the desktop aspect can bring the address bar back in.
                return contained(web.at(t).insetBy(s.insetPx))
            }
        }
        var rects: [SIMD4<Float>] = []
        rects.reserveCapacity(n)
        var k = 0
        for i in 0..<n {
            let t = Double(i) / hz
            while k + 1 < changes.count && t >= changes[k + 1].start { k += 1 }
            var r = rect(changes[k].mode, t)
            if k > 0, changes[k].duration > 0 {
                let u = (t - changes[k].start) / changes[k].duration
                if u < 1 { r = PxRect.blend(rect(changes[k - 1].mode, t), r, quintic(u)) }
            }
            rects.append(SIMD4(Float(r.x), Float(r.y), Float(r.w), Float(r.h)))
        }
        return ViewportCropPlan(changes: changes, track: ViewportCropTrack(hz: hz, rects: rects))
    }

    @inline(__always) static func quintic(_ x: Double) -> Double {
        let t = min(max(x, 0), 1)
        return t * t * t * (t * (6 * t - 15) + 10)
    }

    /// Tracked rect at 20 Hz: Gaussian-smoothed, nearest-held across long gaps.
    static func series(_ samples: [ViewportSample], _ duration: Double, _ source: PxRect, sigma: Double,
                       pick: (ViewportSample) -> PxRect?) -> Smoothed {
        let pts: [(t: Double, v: SIMD4<Double>)] = samples.compactMap { sm in
            pick(sm).flatMap { r in
                guard r.isValid, r.maxX.isFinite, r.maxY.isFinite,
                      r.maxX > source.x, r.x < source.maxX,
                      r.maxY > source.y, r.y < source.maxY else { return nil }
                return (t: sm.t, v: SIMD4<Double>(r.x, r.y, r.w, r.h))
            }
        }
        let m = Int((duration * srate).rounded(.up)) + 2
        var raw = [SIMD4<Double>](repeating: SIMD4(source.x, source.y, source.w, source.h), count: m)
        if !pts.isEmpty {
            var j = 0
            for k in 0..<m {
                let t = Double(k) / srate
                while j + 1 < pts.count && pts[j + 1].t <= t { j += 1 }
                let a = pts[j], b = pts[min(j + 1, pts.count - 1)]
                var u = b.t > a.t ? min(max((t - a.t) / (b.t - a.t), 0), 1) : 0
                if b.t - a.t > 1.0 { u = (t - a.t) < (b.t - t) ? 0 : 1 }
                raw[k] = a.v + (b.v - a.v) * u
            }
        }
        // Quantize to whole source pixels. A stable AXWebArea then bakes to
        // bit-identical rects instead of breathing by subpixel amounts as the
        // Gaussian tail follows ±1px AX jitter (the aspectFit note at the
        // bottom of this file). Quintic mode blends stay continuous because
        // they interpolate BETWEEN quantized endpoints.
        func quantized(_ v: SIMD4<Double>) -> SIMD4<Double> {
            SIMD4(v.x.rounded(.toNearestOrAwayFromZero),
                  v.y.rounded(.toNearestOrAwayFromZero),
                  max(v.z.rounded(.toNearestOrAwayFromZero), 1),
                  max(v.w.rounded(.toNearestOrAwayFromZero), 1))
        }
        guard sigma.isFinite, sigma > 0 else { return Smoothed(data: raw.map(quantized)) }
        let sd = max(min(sigma, 2) * srate, 0.01), r = Int((3 * sd).rounded(.up))
        guard r >= 1 else { return Smoothed(data: raw.map(quantized)) }
        var kern = (-r...r).map { exp(-Double($0 * $0) / (2 * sd * sd)) }
        let ks = kern.reduce(0, +)
        kern = kern.map { $0 / ks }
        var out = raw
        for k in 0..<m {
            var acc = SIMD4<Double>(repeating: 0), ws = 0.0
            for d in -r...r {
                let i = k + d
                if i < 0 || i >= m { continue }
                acc += raw[i] * kern[d + r]
                ws += kern[d + r]
            }
            out[k] = acc / ws
        }
        return Smoothed(data: out.map(quantized))
    }

    fileprivate static let maxObservationAge = 1.0

    static func baseRuns(_ samples: [ViewportSample], _ s: CropSettings, _ duration: Double) -> [Run] {
        var runs = [Run(start: 0, end: duration, mode: .full)]
        func change(to mode: CropMode, at time: Double, expired: Bool = false) {
            guard time < duration, runs.last?.mode != mode else { return }
            if time <= runs[runs.count - 1].start {
                runs[runs.count - 1].mode = mode
            } else {
                runs[runs.count - 1].end = time
                runs.append(Run(start: time, end: duration, mode: mode, expired: expired))
            }
        }

        var previousTime: Double?
        for sample in samples {
            var start = sample.t
            if let previousTime {
                let expires = previousTime + maxObservationAge
                if sample.t > expires {
                    change(to: .full, at: expires, expired: true)
                } else {
                    start = (previousTime + sample.t) / 2
                }
            } else if sample.t <= 0.15 {
                // The viewport timer may start one tick after the first source frame.
                start = 0
            }
            let valid = sample.front && sample.webValid && sample.web.isValid &&
                sample.web.w >= s.minWebWidthPx && sample.web.h >= s.minWebHeightPx
            change(to: valid ? .content : .full, at: start)
            previousTime = sample.t
        }
        if let previousTime {
            change(to: .full, at: previousTime + maxObservationAge, expired: true)
        }
        return runs
    }

    static func mergeShortRuns(_ runs: inout [Run], _ minDwell: Double) {
        var i = 1
        while i < runs.count - 1 {
            if !runs[i].expired, runs[i].end - runs[i].start < minDwell {
                runs[i - 1].end = runs[i].end
                runs.remove(at: i)
                if i < runs.count, runs[i].mode == runs[i - 1].mode {
                    runs[i - 1].end = runs[i].end
                    runs.remove(at: i)
                }
                i = max(1, i - 1)
            } else { i += 1 }
        }
    }

    /// Intervals where the full screen is revealed while the user works in
    /// browser chrome. Chrome typing only: a ui-focus span needs at least one
    /// classified chrome key, and page typing never opens a span. (The legacy
    /// any-typing policy that revealed chrome for page keystrokes is deleted;
    /// persisted values migrate to `chromeTyping` at decode.)
    static func uncropSpans(_ samples: [ViewportSample], _ inp: CropInputs, _ s: CropSettings,
                            _ duration: Double) -> [(Double, Double)] {
        guard s.uncrop != .never else { return [] }
        var raw: [(Double, Double)] = []
        let ckeys = inp.effectiveChromeKeys
        var keyIndex = 0
        var start: Double?
        var last = 0.0
        func close() {
            guard let st = start else { return }
            while keyIndex < ckeys.count, ckeys[keyIndex] < st - 0.2 { keyIndex += 1 }
            let first = keyIndex
            while keyIndex < ckeys.count, ckeys[keyIndex] <= last + 0.5 { keyIndex += 1 }
            if first < keyIndex {
                let firstKey = ckeys[first], lastKey = ckeys[keyIndex - 1]
                let reveal = min(st, firstKey)
                let release = max(last, lastKey)
                raw.append((reveal - max(s.uncropLead, s.uncropDuration), release + s.holdAfterTyping))
            }
            start = nil
        }
        for sm in samples {
            if start != nil, sm.t - last > maxObservationAge { close() }
            if sm.front && sm.ui {
                if start == nil { start = sm.t }
                last = sm.t
            } else if start != nil, sm.t - last > 0.3 { close() }
        }
        close()

        for c in inp.uiClicks { raw.append((c - max(s.uncropLead, s.uncropDuration), c + s.holdAfterUIClick)) }
        raw.sort { $0.0 < $1.0 }
        var merged: [(Double, Double)] = []
        let gap = s.uncropDuration + s.recropDuration + 0.4
        for r in raw {
            if let l = merged.last, r.0 - l.1 < gap { merged[merged.count - 1].1 = max(l.1, r.1) }
            else { merged.append(r) }
        }
        return merged.map { (max(0, $0.0), min(duration, $0.1)) }
    }

    /// Non-overlapping rest-to-rest transitions: every blend starts after the
    /// previous one has fully settled, so the crop never jitters mid-flight.
    static func changeList(_ runs: [Run], _ spans: [(Double, Double)], _ s: CropSettings,
                           _ duration: Double) -> [ViewportCropStateChange] {
        func modeAt(_ t: Double) -> CropMode {
            if let o = s.overrides.last(where: { t >= $0.start && t < $0.end }) { return o.mode }
            let base = runs.last(where: { $0.start <= t })?.mode ?? .full
            if base == .content, spans.contains(where: { t >= $0.0 && t < $0.1 }) { return .full }
            return base
        }
        var marks = Set<Double>()
        for r in runs { marks.insert(r.start) }
        for sp in spans { marks.insert(sp.0); marks.insert(sp.1) }
        for o in s.overrides { marks.insert(o.start); marks.insert(o.end) }
        var out = [ViewportCropStateChange(start: 0, duration: 0, mode: modeAt(0))]
        for b in marks.sorted() where b > 0 && b < duration {
            let m = modeAt(b + 1e-4)
            let prev = out[out.count - 1]
            guard m != prev.mode else { continue }
            let (start, dur): (Double, Double)
            switch (prev.mode, m) {
            case (.content, .full):   (start, dur) = (b, s.uncropDuration)
            case (.full, .content):   (start, dur) = (b, s.recropDuration)
            default:                  (start, dur) = (b - 0.05, s.appSwitchDuration)
            }
            out.append(ViewportCropStateChange(
                start: max(max(0, start), prev.start + prev.duration + 0.10),
                duration: dur, mode: m))
        }
        return out
    }
}

// MARK: - Source-pixel geometry for the true crop

public extension SmartCropPlanner {
    /// PxRect twin of the CGRect aspect fit. Grows a detected content rect to
    /// the source aspect about its centre, then clamps inside the source. This
    /// is the final step of the AUTO-CROP path: the resulting rect is a crop
    /// of the source pixels, fitted to the output frame by the compositor.
    static func aspectFit(_ rect: PxRect, source: PxRect) -> PxRect {
        guard rect.w > 1, rect.h > 1, source.w > 1, source.h > 1 else { return rect }
        let target = source.w / source.h
        // A rect already within 0.5% of the output aspect is passed through
        // unchanged (only its origin is clamped). Growing such a rect by a
        // fraction of a pixel is what makes a stable AXWebArea crop breathe by
        // a pixel between frames.
        if abs(rect.aspect - target) <= 0.005 * target,
           rect.w <= source.w, rect.h <= source.h {
            return PxRect(x: min(max(rect.x, source.x), source.maxX - rect.w),
                          y: min(max(rect.y, source.y), source.maxY - rect.h),
                          w: rect.w, h: rect.h)
        }
        var w = rect.w, h = rect.h
        if w / h < target { w = h * target } else { h = w / target }
        if w > source.w { w = source.w; h = w / target }
        if h > source.h { h = source.h; w = h * target }
        let x = min(max(rect.cx - w / 2, source.x), source.maxX - w)
        let y = min(max(rect.cy - h / 2, source.y), source.maxY - h)
        return PxRect(x: x, y: y, w: w, h: h)
    }
}

public extension CropPlanner {
    /// Vision fallback: maps `ChromeDetector`'s window-relative edge result
    /// into a source-pixel crop rect, already aspect-fitted and clamped. The
    /// capture path uses this when no AXWebArea is available; the result has
    /// exactly the same shape as the AX-derived `.content` rect, so the rest
    /// of the planner (smoothing, debounce, transitions) is unchanged.
    static func contentRect(fromEdges edges: [Float], gridW: Int, gridH: Int,
                            window: PxRect, source: PxRect,
                            settings: ChromeDetector.Settings = ChromeDetector.Settings(),
                            insetPx: Double = 2) -> PxRect? {
        guard let detected = ChromeDetector.contentRect(edges: edges, gridW: gridW, gridH: gridH,
                                                        window: window, s: settings) else { return nil }
        return SmartCropPlanner.aspectFit(detected.insetBy(insetPx), source: source)
            .intersection(source)
    }
}

