import Foundation
import CoreGraphics
import LumenCore
import LumenProject

/// A moment an agent or a human explicitly marked, already converted to
/// source seconds and normalized source coordinates. A marker is a statement
/// that this moment matters, so the zoom planner treats it as intent rather
/// than inferring importance from raw input alone.
public struct DirectorMarker: Sendable, Equatable {
    public var start: Double
    public var end: Double
    /// Normalized source rect of the thing the step was about, when known.
    public var rect: CGRect?
    public var label: String?
    public init(start: Double, end: Double, rect: CGRect? = nil, label: String? = nil) {
        self.start = start; self.end = end; self.rect = rect; self.label = label
    }
}

public struct DirectorInput: Sendable {
    public var events: [InputEvent]
    public var source: SourceInfo
    public var vad: [ClosedRange<Double>]
    public var ax: [AXFrame]
    public var face: [FaceSample]
    public var webcamAspect: Float
    public var activity: [ActivityPoint]
    /// 10 Hz 48x27 energy grids from the activity analyzer (F2).
    public var activityGrids: [ActivityGrid]
    /// Browser viewport observations from the AXWebArea recorder (F1).
    public var viewportSamples: [ViewportSample]
    public var transcript: Transcript?
    public var ocr: [OCRDetection]
    public var personMask: PersonMaskInfo?
    public var typing: [TypingTrace]
    public var markers: [DirectorMarker]
    public init(events: [InputEvent], source: SourceInfo, vad: [ClosedRange<Double>] = [], ax: [AXFrame] = [],
                face: [FaceSample] = [], webcamAspect: Float = 16.0 / 9, activity: [ActivityPoint] = [],
                activityGrids: [ActivityGrid] = [], viewportSamples: [ViewportSample] = [],
                transcript: Transcript? = nil, ocr: [OCRDetection] = [], personMask: PersonMaskInfo? = nil,
                typing: [TypingTrace] = [], markers: [DirectorMarker] = []) {
        self.events = events; self.source = source; self.vad = vad; self.ax = ax; self.face = face
        self.webcamAspect = webcamAspect; self.activity = activity; self.activityGrids = activityGrids
        self.viewportSamples = viewportSamples
        self.transcript = transcript; self.ocr = ocr; self.personMask = personMask; self.typing = typing
        self.markers = markers
    }
}

/// Reusable stage cache for interactive replans. Only stages that do not
/// depend on the zoom/camera parameters are retained; everything else is
/// still recomputed, so the result is identical to a cold derive.
public struct DeriveCache: Sendable {
    struct CursorKey: Equatable {
        var style: CursorStyle
        var taps: [TapIndicator]
        var timeMap: [Double]
        var source: SIMD3<Double>
        var events: [InputEvent]
    }
    var cursorKey: CursorKey?
    var cursor: (CursorTrack, [ClickFX])?

    /// SMOOTHNESS: the zoom planner only reads the camera parameters, the
    /// source-time map, the manual segments and the recorded input. A
    /// style-only edit (padding, colours) must not re-run it.
    struct PlanKey: Equatable {
        var camera: CameraParams
        var activity: ActivitySettings
        var crop: CropSettings
        var signature: [Double]
        var digest: UInt64
        var manual: [ZoomSegment]
        var source: SIMD3<Double>
        var canvasAspect: Double
    }
    var planKey: PlanKey?
    var plan: ZoomPlanner.ZoomPlan?
    struct ActivityKey: Equatable {
        var digest: UInt64
        var settings: ActivitySettings
        var width: Int
        var height: Int
    }
    var activityKey: ActivityKey?
    var activityResult: ActivityResult?

    /// Smart crop depends on its own config and the same recorded evidence.
    /// PlanKey is the zoom-planner cache and must not be repurposed.
    struct CropKey: Equatable {
        var config: SmartCropConfig
        var digest: UInt64
        var signature: [Double]
        var source: SIMD3<Double>
    }
    var cropKey: CropKey?
    var crop: CropTrack?

    /// Same idea for the speed-ramp planner.
    struct RampKey: Equatable {
        // Only controls actually consumed by SpeedRamps.plan. Gain, sound
        // selection and mastering must not invalidate the speed-ramp cache.
        var minIdle: Double
        var maxSpeed: Double
        var activity: ActivitySettings
        var signature: [Double]
        var vad: [ClosedRange<Double>]
        var digest: UInt64
        var backing: Double
    }
    var rampKey: RampKey?
    var ramps: [SpeedRamp]?

    public init() {}
}

extension TimeMap {
    /// The part of the time map the planners read: trim and cuts. The auto
    /// ramps are excluded — they are an output of the derive, not an input.
    var sourceSignature: [Double] {
        [trimStart, trimEnd] + cuts.flatMap { [$0.start, $0.end] }
    }
}

extension TimeMap {
    /// Auto speed-ramp ids are regenerated per replan, so `==` on the ramp
    /// array never matches a cached stage. Key on the values that matter.
    var signature: [Double] {
        [trimStart, trimEnd] + cuts.flatMap { [$0.start, $0.end] }
            + ramps.flatMap { [$0.start, $0.end, $0.speed] }
    }
}

public enum Director {
    /// Label carried by a live user zoom-intent marker (Recordly
    /// Ctrl+Alt+Z concept, plan §3.6). Capture-side creation of the
    /// underlying CaptureMarker is a patch request (see PR body): this
    /// helper builds the planner-side DirectorMarker with the same
    /// provenance (host/source seconds + normalized rect) so the
    /// planner consumes it as ground truth (§5.4), never as a hint.
    public static let liveZoomMarkerLabel = "live-zoom"

    /// Build a DirectorMarker for a live zoom intent at a source-pixel
    /// cursor position. Returns nil for non-finite/out-of-source input —
    /// a live marker with no location must invent nothing (planner
    /// marker rules already enforce this; fail here earlier and louder).
    /// The rect is a small clamp-inside frame around the cursor so the
    /// marker frames its subject without needing a coincident click.
    public static func liveZoomMarker(start: Double, end: Double, cursorX: Double, cursorY: Double,
                                      source: SourceInfo) -> DirectorMarker? {
        let w = Double(source.width), h = Double(source.height)
        guard start.isFinite, end.isFinite, end >= start,
              cursorX.isFinite, cursorY.isFinite, w > 0, h > 0,
              cursorX >= 0, cursorX <= w, cursorY >= 0, cursorY <= h else { return nil }
        let rw = min(0.08 * w, w), rh = min(0.08 * h, h)
        let x = min(max(cursorX - rw / 2, 0), w - rw)
        let y = min(max(cursorY - rh / 2, 0), h - rh)
        let rect = CGRect(x: x / w, y: y / h, width: rw / w, height: rh / h)
        return DirectorMarker(start: start, end: max(end, start + 0.4), rect: rect, label: liveZoomMarkerLabel)
    }

    /// Convert stored markers into planner markers: screen points become
    /// normalized source coordinates. Rects that are too small, off-screen or
    /// implausible are dropped instead of inventing a target.
    ///
    /// One implementation on purpose — the stop-time plan and the editor derive
    /// must read the same evidence, or the same recording gets two different
    /// zoom plans depending on whether the editor was opened.
    public static func directorMarkers(_ items: [(marker: CaptureMarker, start: Double, end: Double)],
                                       source: SourceInfo) -> [DirectorMarker] {
        let scale = max(source.backingScale, 1)
        let W = Double(source.width), H = Double(source.height)
        return items.map { item in
            var rect: CGRect?
            if let r = item.marker.rect, W > 0, H > 0 {
                let x = (r.minX - source.originX) * scale / W
                let y = (r.minY - source.originY) * scale / H
                let w = r.width * scale / W
                let h = r.height * scale / H
                if w >= 0.005, h >= 0.005, x >= -0.05, y >= -0.05,
                   x + w <= 1.05, y + h <= 1.05 {
                    rect = CGRect(x: x, y: y, width: w, height: h)
                }
            }
            return DirectorMarker(start: item.start, end: max(item.end, item.start),
                                  rect: rect, label: item.marker.label)
        }
    }

    /// Run only the event-based zoom planner at recording stop, without
    /// rendering, speech analysis, waveform work or audio mixing.
    ///
    /// Markers are passed because the capture sidecar already has them; typing
    /// and visual activity are not, because they come from the background
    /// analysis that runs after the editor opens. That analysis re-derives the
    /// plan from the full evidence set, so this is a seed, not the last word.
    public static func planRecordingZoom(events: [InputEvent], ax: [AXFrame],
                                         source: SourceInfo, timeline: Timeline,
                                         markers: [DirectorMarker] = [], viewportSamples: [ViewportSample] = []) -> [ZoomSegment] {
        guard timeline.camera.autoZoom else { return timeline.zoom.filter { $0.origin == .manual } }
        let manual = timeline.zoom.filter { $0.origin == .manual }
        let avoid = manual.map { min($0.start, $0.end)...max($0.start, $0.end) }
        let suppressed = Set(timeline.suppressedAuto)
        let viewport = CropPlanner.plan(samples: viewportSamples,
            inputs: CropInputs.make(events: events, samples: viewportSamples), duration: source.duration,
            source: PxRect(x: 0, y: 0, w: Double(source.width), h: Double(source.height)), settings: timeline.cropSettings)
        let automatic = ZoomPlanner.planSegments(events: events, ax: ax, typing: [], activity: [], src: source, p: timeline.camera, tm: timeline.timeMap, avoid: avoid, markers: markers, crop: viewport.track, canvasAspect: timeline.style.aspectRatio)
        return (manual + automatic.filter { !suppressed.contains($0.id.uuidString) }).sorted { $0.start < $1.start }
    }

    /// Pure and deterministic: same input, same Timeline. Replaces only .auto zoom/ramps; .manual survive.
    public static func derive(_ tl: Timeline, input: DirectorInput, revision: Int) -> Timeline {
        var cache = DeriveCache()
        return derive(tl, input: input, revision: revision, cache: &cache)
    }

    /// Cache-aware overload used by the interactive editor. The returned
    /// Timeline is byte-for-byte identical to the uncached call.
    public static func derive(_ tl: Timeline, input: DirectorInput, revision: Int, cache: inout DeriveCache) -> Timeline {
        // SMOOTHNESS: this path never cancels, so the result is identical to
        // the cancellable one. (`?? tl` is unreachable; it avoids a force
        // unwrap on a path that must never trap.)
        deriveCancellable(tl, input: input, revision: revision, cache: &cache, cancelled: { false }) ?? tl
    }

    /// SMOOTHNESS: a cancelled derive must be able to abandon its work. The
    /// stages are checked between each other, and the camera solve checks
    /// every few thousand samples, so a slider drag no longer queues behind
    /// a full 1440 Hz solve that nobody is waiting for.
    public static func deriveCancellable(_ tl: Timeline, input: DirectorInput, revision: Int,
                                         cache: inout DeriveCache, cancelled: () -> Bool) -> Timeline? {
        var t = tl
        // Hostile-input law (A15 battery): events that cannot be placed in
        // time or space (non-finite t/x/y — e.g. t = ∞/1e300 from a corrupt
        // stream) must never reach the Int conversions downstream, where
        // Int(1e300) traps and kills the whole derive. Drop those, and
        // clamp the rest into the recording window.
        var input = input
        let recordWindow: Double? = input.source.duration.isFinite && input.source.duration > 0
            ? input.source.duration : nil
        input.events = input.events.compactMap { event -> InputEvent? in
            guard event.t.isFinite, event.x.isFinite, event.y.isFinite else { return nil }
            var placed = event
            if let recordWindow { placed.t = min(max(placed.t, 0), recordWindow) }
            return placed
        }
        let src = input.source
        var followPaths: [UUID: [(t: Double, c: SIMD2<Double>)]] = [:]
        if cancelled() { return nil }
        let digest = inputDigest(input)
        // F2: one pure activity pass feeds both the zoom planner and the speed-ramp planner.
        let activityKey = DeriveCache.ActivityKey(digest: digest, settings: t.activity,
                                                   width: src.width, height: src.height)
        let activityResult: ActivityResult
        if cache.activityKey == activityKey, let cached = cache.activityResult {
            activityResult = cached
        } else {
            activityResult = ActivityShotBuilder.build(grids: input.activityGrids,
                source: (Double(src.width), Double(src.height)),
                inputs: ActivityInputs.make(events: input.events), settings: t.activity)
            if cancelled() { return nil }
            cache.activityKey = activityKey; cache.activityResult = activityResult
        }
        // F1: one pure browser-crop pass produces a dense 480 Hz source-pixel track.
        let viewportPlan = CropPlanner.plan(samples: input.viewportSamples,
                                            inputs: CropInputs.make(events: input.events, samples: input.viewportSamples),
                                            duration: src.duration,
                                            source: PxRect(x: 0, y: 0, w: Double(src.width), h: Double(src.height)),
                                            settings: t.cropSettings)
        var tm = t.timeMap
        if tm.sourceDuration != src.duration && tm.trimEnd <= 0 {
            tm = TimeMap(sourceDuration: src.duration, trimStart: 0, trimEnd: src.duration, ramps: tm.ramps, cuts: tm.cuts)
        }
        // time map first: camera runs in output time
        if t.audio.speedRampsAuto {
            let manualRamps = tm.ramps.filter { $0.origin == .manual }
            let rkey = DeriveCache.RampKey(minIdle: t.audio.speedRampMinIdle, maxSpeed: t.audio.speedRampMaxSpeed,
                                               activity: t.activity, signature: tm.sourceSignature,
                                           vad: input.vad, digest: digest, backing: src.backingScale)
            let planned: [SpeedRamp]
            if cache.rampKey == rkey, let cached = cache.ramps {
                planned = cached
            } else {
                planned = SpeedRamps.plan(events: input.events, vad: input.vad, tm: tm, audio: t.audio,
                                          backing: src.backingScale, activity: input.activity,
                                          busy: activityResult.mergedBusy)
                cache.rampKey = rkey; cache.ramps = planned
            }
            // AGENT: automatic ramps removed by the user must stay removed after every derive.
            let suppressed = Set(t.suppressedAuto)
            tm.ramps = manualRamps + planned.filter { !suppressed.contains($0.id.uuidString) }
        }
        if cancelled() { return nil }
        t.timeMap = tm
        var autoKinds: [UUID: ZoomPlanner.IntentKind] = [:]
        var protectedVisual: Set<UUID> = []
        if t.camera.autoZoom {
            let manual = t.zoom.filter { $0.origin == .manual }
            let avoid = manual.map { min($0.start, $0.end)...max($0.start, $0.end) }
            let pkey = DeriveCache.PlanKey(camera: t.camera, activity: t.activity, crop: t.cropSettings,
                                           signature: tm.sourceSignature, digest: digest, manual: manual,
                                           source: SIMD3(Double(src.width), Double(src.height), src.backingScale),
                                           canvasAspect: t.style.aspectRatio)
            let planned: ZoomPlanner.ZoomPlan
            if cache.planKey == pkey, let cached = cache.plan {
                planned = cached
            } else {
                planned = ZoomPlanner.plan(events: input.events, ax: input.ax, typing: input.typing, activity: [], src: src, p: t.camera, tm: tm, avoid: avoid, markers: input.markers, activityShots: activityResult.shots, crop: viewportPlan.track, canvasAspect: t.style.aspectRatio)
                cache.planKey = pkey; cache.plan = planned
            }
            autoKinds = planned.kinds
            protectedVisual = planned.protectedVisual
            // AGENT: applying suppression here covers normal derives as well as explicit replans.
            let suppressed = Set(t.suppressedAuto)
            t.zoom = (manual + planned.segments.filter { !suppressed.contains($0.id.uuidString) }).sorted { $0.start < $1.start }
            // SMOOTHNESS: the caret paths travel with the plan and become the
            // camera's continuous follow targets.
            followPaths = planned.follow.mapValues { path in
                path.map { (tm.output(atSource: $0.t), $0.p) }
            }
        } else {
            t.zoom.removeAll { $0.origin == .auto }
        }
        if cancelled() { return nil }
        let key = DeriveCache.CursorKey(style: t.cursor, taps: t.overlays.taps, timeMap: tm.signature,
                                       source: SIMD3(Double(src.width), Double(src.height), src.backingScale),
                                       events: input.events)
        let cursor: CursorTrack, clicks: [ClickFX]
        if cache.cursorKey == key, let cached = cache.cursor {
            (cursor, clicks) = cached
        } else {
            let result = CursorPipeline.run(events: input.events, taps: t.overlays.taps, st: t.cursor, tm: tm, src: src)
            cache.cursorKey = key; cache.cursor = result
            (cursor, clicks) = result
        }
        if cancelled() { return nil }
        let cropKey = DeriveCache.CropKey(config: t.smartCrop, digest: digest,
                                          signature: tm.sourceSignature,
                                          source: SIMD3(Double(src.width), Double(src.height), src.backingScale))
        let crop: CropTrack
        if cache.cropKey == cropKey, let cached = cache.crop {
            crop = cached
        } else {
            // The offline browser-chrome planner was removed; the live
            // AXWebArea path in ViewportRecorder covers it. No crop keyframes.
            crop = CropTrack()
            cache.cropKey = cropKey; cache.crop = crop
        }
        if cancelled() { return nil }
        let size = SIMD2(Double(src.width), Double(src.height))
        let viewport = DenseCropTrack(hz: viewportPlan.track.hz,
                                      rects: input.viewportSamples.isEmpty && viewportPlan.track.rects.count == 1 ? [] : viewportPlan.track.rects)
        // The camera clamps against the same aspect the renderer draws: the
        // renderer samples/draws `CropSpace.baseView(crop, drawAspect)`, so the
        // camera's view and clamp use the drawn quad's aspect — never the
        // canvas aspect.
        let drawAspect = size.x / max(size.y, 1.0)
        guard let cam = CameraSolver.solve(zoom: t.zoom, tm: tm, cursor: cursor, p: t.camera, src: size,
                                           outDur: tm.outputDuration, loop: t.cursor.loop,
                                           crop: viewport, aspect: drawAspect,
                                           kinds: autoKinds, protectedVisual: protectedVisual,
                                           framingCanvasAspect: t.webcam == nil ? t.style.aspectRatio : nil,
                                           follow: followPaths,
                                           cancelled: cancelled) else { return nil }
        let placement = WebcamPlacement.solve(t, tm: tm, cam: cam, cursor: cursor, src: size, vad: input.vad,
                                             outDur: tm.outputDuration, clicks: clicks, crop: viewport)
        let layoutSpans = LayoutSolver.spans(t, tm, hasWebcam: t.webcam != nil)
        let layoutTimeMap = tm
        let viewportAtOutput: (@Sendable (Double) -> PxRect)? = viewport.rects.isEmpty ? nil : { @Sendable time in
            viewport.rect(at: layoutTimeMap.source(atOutput: time))
        }
        let layout = LayoutSolver.solve(t, spans: layoutSpans.spans, fallback: layoutSpans.fallback, src: size,
                                        webcamAspect: Double(input.webcamAspect), placement: placement, outDur: tm.outputDuration,
                                        cropAt: viewportAtOutput)
        let autoMasks = MaskTracks.build(input.ocr, plan: t.overlays.privacy, src: src,
                                        contexts: PrivacyContextTrack.from(ax: input.ax))
            + MaskTracks.secureFields(events: input.events, ax: input.ax, plan: t.overlays.privacy, src: src,
                                      ocr: input.ocr)
        let captions = CaptionPlanner.plan(words: input.transcript?.words ?? [], tm: tm, p: t.captions, aspect: t.style.aspectRatio,
                                           kindAt: layout.kind(at:), cornerAt: placement.corner(at:))
        if cancelled() { return nil }

        var cues: [SFXCue] = []
        if t.audio.soundEffectsEnabled {
            if t.audio.clickSounds {
                cues += clicks.map { SFXCue(t: $0.t, kind: .click, gainDb: t.audio.clickGainDb) }
            }
            if t.audio.keySounds {
                // Explicit OS autorepeat is never a new physical press. Legacy
                // down-only streams have no reliable release state, so retain
                // their events instead of silencing all subsequent presses.
                // Secure fields must never produce an audible key cue, on
                // either the press or the paired release.
                let paired = Set(input.events.lazy.filter { $0.kind == .keyUp }.map(\.keyCode))
                var held = Set<UInt16>()
                var privateKeys = Set<UInt16>()
                for event in input.events.sorted(by: { $0.t < $1.t }) {
                    let release: Bool
                    switch event.kind {
                    case .keyDown:
                        guard !event.isKeyRepeat else { continue }
                        if paired.contains(event.keyCode) {
                            guard held.insert(event.keyCode).inserted else { continue }
                        }
                        if event.axFrameIndex > 0, Int(event.axFrameIndex) <= input.ax.count,
                           input.ax[Int(event.axFrameIndex) - 1].secure { privateKeys.insert(event.keyCode); continue }
                        release = false
                    case .keyUp:
                        guard held.remove(event.keyCode) != nil else { continue }
                        if privateKeys.remove(event.keyCode) != nil { continue }
                        release = true
                    case .flagsChanged:
                        // Old recordings did not persist the modifier keycode.
                        guard [54, 55, 56, 57, 58, 59, 60, 61, 62, 63].contains(Int(event.keyCode)) else { continue }
                        let mask: UInt16
                        switch event.keyCode {
                        case 54, 55: mask = 0x10
                        case 56, 60: mask = 0x02
                        case 57: mask = 0x01
                        case 58, 61: mask = 0x08
                        case 59, 62: mask = 0x04
                        default: mask = 0x80
                        }
                        if held.remove(event.keyCode) != nil { release = true }
                        else if event.flags & mask != 0 { held.insert(event.keyCode); release = false }
                        else { continue }
                    default: continue
                    }
                    guard event.t.isFinite, event.t >= tm.trimStart, event.t < tm.trimEnd, !tm.isCut(event.t) else { continue }
                    cues.append(SFXCue(t: tm.output(atSource: event.t), kind: .key, gainDb: 0,
                                       keyCode: event.keyCode, isKeyRelease: release))
                }
            }
        }
        if t.audio.soundEffectsEnabled && t.audio.whooshes {
            // SMOOTHNESS: one whoosh pair per SCENE, not per segment. A
            // retarget produces abutting segments, and a whoosh-out right on
            // top of a whoosh-in reads as a stutter in the middle of one
            // continuous zoom.
            var scenes: [(start: Double, end: Double, scale: Double)] = []
            for z in t.zoom.sorted(by: { $0.start < $1.start }) {
                if let last = scenes.last, z.start - last.end <= 0.05 {
                    scenes[scenes.count - 1].end = max(last.end, z.end)
                    scenes[scenes.count - 1].scale = max(last.scale, z.scale)
                } else {
                    scenes.append((z.start, z.end, z.scale))
                }
            }
            for s in scenes {
                let a = tm.output(atSource: s.start), b = tm.output(atSource: s.end)
                guard b - a > 0.2 else { continue }
                // Small zooms still need an audible whoosh: floor at -9 dB,
                // rise gently with zoom magnitude, never above -2 dB.
                let g = clamp(-9 + 5 * (s.scale - 1), -9, -2)
                cues.append(SFXCue(t: a, kind: .whooshIn, gainDb: g + t.audio.zoomInGainDb))
                cues.append(SFXCue(t: b, kind: .whooshOut, gainDb: g + t.audio.zoomOutGainDb))
            }
        }
        cues.sort { $0.t < $1.t }

        // duck envelope @100 Hz from voice activity
        let dn = Int(tm.outputDuration * 100) + 2
        var voice = [Bool](repeating: false, count: dn)
        for r in input.vad {
            let a = max(Int(tm.output(atSource: r.lowerBound) * 100), 0), b = min(Int(tm.output(atSource: r.upperBound) * 100), dn - 1)
            if b >= a { for i in a...b { voice[i] = true } }
        }
        var duck = [Float](repeating: 1, count: dn)
        var g = 1.0
        let lowG = pow(10, t.audio.duckDepthDb / 20)
        for i in 0..<dn {
            let tgt = voice[i] ? lowG : 1.0
            let tc = tgt < g ? t.audio.duckAttack : t.audio.duckRelease
            g += (tgt - g) * (1 - exp(-0.01 / tc)); duck[i] = Float(g)
        }
        // Shortcut pills are detected from recorded key events in SOURCE time
        // and mapped to OUTPUT time once, here, so preview and export share one
        // deterministic track (the renderer never needs the raw event log).
        let shortcutPills = ShortcutDetector.displays(in: input.events, plan: t.shortcutOverlay).map {
            ShortcutDisplay(start: tm.output(atSource: $0.start), end: tm.output(atSource: $0.end),
                            text: $0.text, keyCode: $0.keyCode)
        }
        t.derived = DerivedTracks(revision: revision, sourceSize: size, outputDuration: tm.outputDuration, cursor: cursor, camera: cam,
                                  clicks: clicks, cues: cues, duck: duck, face: WebcamFraming.solve(input.face, tm: tm, camera: cam, layout: t.webcam),
                                  webcamAspect: input.webcamAspect, layout: layout, placement: placement,
                                   captions: captions, autoMasks: autoMasks, personMask: input.personMask, crop: crop,
                                   viewportCrop: viewport, shortcutPills: shortcutPills)
        if ProcessInfo.processInfo.environment["LUMEN_ZOOM_DEBUG"] == "1" {
            let cam = t.derived?.camera
            for event in input.events where event.kind == .down && event.button == 0 {
                let outTime = tm.output(atSource: event.t)
                let frame = t.evaluate(at: outTime)
                // Per-click: target lz, arrival at click, click in viewport (normalised).
                let idx = min(max(Int(outTime * (cam?.rate ?? gridRate)), 0), (cam?.lz.count ?? 1) - 1)
                let lzNow = (cam?.lz.isEmpty == false) ? Double(cam!.lz[idx]) : log(Double(frame.cameraScale))
                let targetScale = t.zoom.first { abs($0.start - event.t) < 0.01 }?.scale
                                    ?? t.zoom.first { event.t >= $0.start && event.t <= $0.end }?.scale ?? 1
                let targetLz = log(targetScale)
                let arrival = targetLz > 0.001 ? lzNow / targetLz : 0
                let vw = Double(src.width) / Double(frame.cameraScale), vh = Double(src.height) / Double(frame.cameraScale)
                let vx = (Double(event.x) - (Double(frame.cameraCenter.x) - vw / 2)) / vw
                let vy = (Double(event.y) - (Double(frame.cameraCenter.y) - vh / 2)) / vh
                let message = String(format: "LUMEN_ZOOM event=%.5f source=%.5f output=%.5f click=(%.1f,%.1f) focus=(%.1f,%.1f) scale=%.3f target_lz=%.3f arrival=%.3f viewport=(%.3f,%.3f)\n",
                                     event.t, event.t, outTime, event.x, event.y,
                                     frame.cameraCenter.x, frame.cameraCenter.y, frame.cameraScale,
                                     targetLz, arrival, vx, vy)
                FileHandle.standardError.write(Data(message.utf8))
            }
            let zs = t.zoom.sorted { $0.start < $1.start }
            for (a, b) in zip(zs, zs.dropFirst()) {
                let ta = tm.output(atSource: a.end), tb = tm.output(atSource: b.start)
                guard tb > ta, tb - ta < 2.2, let track = t.derived?.camera, !track.lz.isEmpty else { continue }
                let first = min(max(Int(ta * track.rate), 0), track.lz.count - 1)
                let last = min(max(Int(tb * track.rate), first), track.lz.count - 1)
                let lo = track.lz[first...last].min() ?? 0
                FileHandle.standardError.write(Data(String(format: "LUMEN_DIP gap=%.2f minScale=%.3f expected>=%.3f\n",
                    tb - ta, exp(Double(lo)), min(a.scale, b.scale) * 0.98).utf8))
            }
            for e in input.events where e.kind == .keyDown && e.axFrameIndex > 0 && Int(e.axFrameIndex) <= input.ax.count {
                guard let c = input.ax[Int(e.axFrameIndex) - 1].caret else { continue }
                let o = tm.output(atSource: e.t), f = t.evaluate(at: o)
                let vw = Double(src.width) / Double(f.cameraScale), vh = Double(src.height) / Double(f.cameraScale)
                let nx = (c.x + c.w / 2 - (Double(f.cameraCenter.x) - vw / 2)) / vw
                let ny = (c.y + c.h / 2 - (Double(f.cameraCenter.y) - vh / 2)) / vh
                FileHandle.standardError.write(Data(String(format: "LUMEN_TYPING t=%.3f scale=%.2f caret_in_view=(%.2f,%.2f)\n", e.t, f.cameraScale, nx, ny).utf8))
            }
        }
        return t
    }

    /// SMOOTHNESS: digest of everything the zoom/ramp planners read. A
    /// style-only edit keeps the digest, a changed click does not.
    private static func inputDigest(_ input: DirectorInput) -> UInt64 {
        var h = Hasher()
        for e in input.events {
            h.combine(e.t); h.combine(e.kind); h.combine(e.x); h.combine(e.y)
            h.combine(e.button); h.combine(e.keyCode); h.combine(e.flags)
            h.combine(e.cursorShape); h.combine(e.axFrameIndex); h.combine(e.scrollDelta)
        }
        for f in input.ax {
            h.combine(f.x); h.combine(f.y); h.combine(f.w); h.combine(f.h)
            // The caret is the exact point typing zoom aims at, and the anchor
            // says whether it is fresh enough to trust. Hashing only the field
            // frame let a caret move (or a stale anchor) reuse a cached plan
            // that lands on the old point — the "accuracy is almost 0" report.
            h.combine(f.caret?.x); h.combine(f.caret?.y)
            h.combine(f.caret?.w); h.combine(f.caret?.h)
            h.combine(f.anchor?.epoch); h.combine(f.anchor?.sampledAt)
            h.combine(f.anchor?.resolved); h.combine(f.anchor?.appName)
            h.combine(f.anchor?.windowID); h.combine(f.anchor?.host); h.combine(f.label); h.combine(f.secure)
            h.combine(f.sampledAt)
        }
        for t in input.typing {
            h.combine(t.t0); h.combine(t.t1)
            h.combine(t.rect?.origin.x); h.combine(t.rect?.origin.y)
            h.combine(t.rect?.size.width); h.combine(t.rect?.size.height)
            h.combine(t.line?.origin.x); h.combine(t.line?.origin.y)
            h.combine(t.line?.size.width); h.combine(t.line?.size.height)
            // Pixel fallback now validates actual sample coordinates and provenance.
            for s in t.samples {
                h.combine(s.t); h.combine(s.x); h.combine(s.y)
                h.combine(s.confidence); h.combine(s.evidence.rawValue)
            }
        }
        for a in input.activity {
            h.combine(a.t); h.combine(a.x); h.combine(a.y); h.combine(a.coverage)
            h.combine(a.region?.minX); h.combine(a.region?.minY)
            h.combine(a.region?.width); h.combine(a.region?.height)
        }
        // Same timestamps/count can carry different evidence after reanalysis.
        // Hash the small contiguous payload, not merely its time bounds.
        h.combine(input.activityGrids.count)
        for grid in input.activityGrids {
            h.combine(grid.t)
            grid.cells.withUnsafeBytes { h.combine(bytes: $0) }
        }
        h.combine(input.viewportSamples.count)
        for sample in input.viewportSamples {
            h.combine(sample.t); h.combine(sample.front); h.combine(sample.ui); h.combine(sample.webValid)
            for rect in [sample.window, sample.web] {
                h.combine(rect.x); h.combine(rect.y); h.combine(rect.w); h.combine(rect.h)
            }
        }
        for m in input.markers {
            h.combine(m.start); h.combine(m.end)
            h.combine(m.rect?.minX); h.combine(m.rect?.minY)
            h.combine(m.rect?.width); h.combine(m.rect?.height)
        }
        return UInt64(bitPattern: Int64(h.finalize()))
    }
}

// MARK: Evaluation

public struct CursorSample: Sendable {
    public var position: SIMD2<Float>, velocity: SIMD2<Float>
    public var opacity: Float, press: Float
    public var shape: UInt16
}
public struct ClickRing: Sendable { public var position: SIMD2<Float>; public var progress: Float }
public struct FrameState: Sendable {
    public var cameraCenter: SIMD2<Float>     // source px
    public var cameraScale: Float
    public var cameraTilt: SIMD2<Float> = .zero       // (yaw, pitch) degrees; renderer homography consumes this in Part 5
    /// Source-pixel crop for intelligent Area capture. `.zero` means no crop.
    public var cropRect: CGRect = .zero
    /// F1: dense browser-content crop at this frame's SOURCE time. Invalid rect means no crop.
    public var crop: PxRect = PxRect(x: 0, y: 0, w: 0, h: 0)
    public var cursor: CursorSample
    public var clickFX: [ClickRing]
    public var webcamCrop: SIMD4<Float>       // uv x, y, w, h
    public var sourceTime: Double
    public var layout: ResolvedLayout
    public var layoutKind: LayoutKind
    public var webcamCorner: WebcamLayout.Corner?
    public var webcamOpacity: Float
    public var caption: CaptionChunk?
    public var emphasis: EmphasisFrame

    public init(cameraCenter: SIMD2<Float>, cameraScale: Float, cameraTilt: SIMD2<Float> = .zero,
                cropRect: CGRect = .zero, crop: PxRect = PxRect(x: 0, y: 0, w: 0, h: 0),
                cursor: CursorSample, clickFX: [ClickRing], webcamCrop: SIMD4<Float>, sourceTime: Double,
                layout: ResolvedLayout = .full, layoutKind: LayoutKind = .screenOnly, webcamCorner: WebcamLayout.Corner? = nil,
                webcamOpacity: Float = 1, caption: CaptionChunk? = nil, emphasis: EmphasisFrame = EmphasisFrame()) {
        self.cameraCenter = cameraCenter; self.cameraScale = cameraScale; self.cameraTilt = cameraTilt; self.cropRect = cropRect; self.crop = crop; self.cursor = cursor
        self.clickFX = clickFX; self.webcamCrop = webcamCrop; self.sourceTime = sourceTime; self.layout = layout
        self.layoutKind = layoutKind; self.webcamCorner = webcamCorner; self.webcamOpacity = webcamOpacity
        self.caption = caption; self.emphasis = emphasis
    }
}

@inline(__always) private func cr(_ a: [Float], _ f: Double) -> Float {
    let i = Int(f.rounded(.down)), u = Float(f - Double(i)), n = a.count
    func g(_ k: Int) -> Float { a[min(max(k, 0), n - 1)] }
    let p0 = g(i - 1), p1 = g(i), p2 = g(i + 1), p3 = g(i + 2)
    return p1 + 0.5 * u * (p2 - p0 + u * (2 * p0 - 5 * p1 + 4 * p2 - p3 + u * (3 * (p1 - p2) + p3 - p0)))
}
@inline(__always) private func qhm(_ p: [Float], _ v: [Float], _ a: [Float], _ f: Double, rate: Double,
                                   monotone: Bool = false) -> Float {
    guard p.count >= 2 else { return p.first ?? 0 }
    let i = min(max(Int(f), 0), p.count - 2)
    let duration = 1 / rate
    let move = QuinticMove(t0: Double(i) * duration, T: duration,
                           x0: Double(p[i]), v0: Double(v[i]), a0: Double(a[i]),
                           x1: Double(p[i + 1]), v1: Double(v[i + 1]), a1: Double(a[i + 1]))
    let value = Float(move.sample(f * duration).x)
    // The bake grid is the source of truth. For a monotone channel (the log
    // zoom) the sub-tick curve must stay between its two bracketing samples:
    // a central-difference velocity can otherwise lift a quintic sliver above
    // a descending release even though both endpoints are exact. At integer
    // ticks this is a no-op, so pixel-exact arrivals are unchanged.
    guard monotone else { return value }
    return min(max(value, min(p[i], p[i + 1])), max(p[i], p[i + 1]))
}
private func cf(_ v: Float, _ lo: Float, _ hi: Float) -> Float { min(max(v, lo), hi) }

extension Timeline {
    /// Pure function of (self, t). Microseconds. Safe to call from any thread.
    public func evaluate(at t0: Double) -> FrameState {
        guard t0.isFinite else {
            return FrameState(cameraCenter: .zero, cameraScale: 1, cameraTilt: .zero,
                              cursor: CursorSample(position: .zero, velocity: .zero, opacity: 0, press: 1, shape: 0),
                              clickFX: [], webcamCrop: [0, 0, 1, 1], sourceTime: 0)
        }
        // Imported clips are composed on the same output clock but carry no
        // recording metadata: no camera move, no cursor, no masks. Returning a
        // synthetic state here keeps one evaluation entry point for preview and
        // export, so a clip can never inherit a stale zoom from the recording.
        if let (clip, time) = clipSource(atOutput: t0) {
            let d = SIMD2(Double(clip.width), Double(clip.height))
            return FrameState(cameraCenter: SIMD2(Float(d.x / 2), Float(d.y / 2)), cameraScale: 1,
                              cursor: CursorSample(position: .zero, velocity: .zero, opacity: 0, press: 1, shape: 0),
                              clickFX: [], webcamCrop: [0, 0, 1, 1], sourceTime: time,
                              layout: .full, layoutKind: .screenOnly, webcamCorner: nil, webcamOpacity: 0,
                              caption: nil,
                              // Manual text blocks live on the OUTPUT clock and
                              // must survive an imported clip. Only recording
                              // metadata (camera, cursor, masks) is synthetic.
                              emphasis: Emphasis.evaluate(overlays: overlays, autoMasks: [],
                                                          sourceTime: t0, cursor: .zero, sourceSize: d))
        }
        guard let d = derived else {
            return FrameState(cameraCenter: .zero, cameraScale: 1, cameraTilt: .zero,
                              cursor: CursorSample(position: .zero, velocity: .zero, opacity: 0, press: 1, shape: 0),
                              clickFX: [], webcamCrop: [0, 0, 1, 1], sourceTime: 0)
        }
        let t = clamp(t0, 0, d.outputDuration), f = t * gridRate
        let c = d.camera, u = d.cursor
        let cameraFrame = t * c.rate
        let sourceTime = timeMap.source(atOutput: t)
        let viewportCrop = d.viewportCrop.rect(at: sourceTime)
        let camN = SIMD2<Double>(Double(qhm(c.nx, c.vx, c.ax, cameraFrame, rate: c.rate)),
                                 Double(qhm(c.ny, c.vy, c.ay, cameraFrame, rate: c.rate)))
        let logZ = qhm(c.lz, c.vz, c.az, cameraFrame, rate: c.rate, monotone: true)
        let visible = CropSpace.visible(crop: viewportCrop,
                                        aspect: d.sourceSize.x / max(d.sourceSize.y, 1.0),
                                        u: camN.x, v: camN.y, logZ: Double(logZ))
        let cam: SIMD2<Float>
        if viewportCrop.isValid, visible.isValid {
            cam = SIMD2(Float(visible.cx), Float(visible.cy))
        } else {
            cam = SIMD2(Float(camN.x * d.sourceSize.x), Float(camN.y * d.sourceSize.y))
        }
        let scale = Float(exp(logZ))
        let tilt = SIMD2<Float>(cr(c.yaw, cameraFrame), cr(c.pitch, cameraFrame))
        let pos = SIMD2<Float>(cr(u.x, f), cr(u.y, f))
        let vel = SIMD2<Float>(cr(u.x, f + 1) - cr(u.x, f - 1), cr(u.y, f + 1) - cr(u.y, f - 1)) * Float(gridRate / 2)
        let cs = CursorSample(position: pos, velocity: vel, opacity: cf(cr(u.opacity, f), 0, 1), press: cr(u.press, f),
                              shape: u.shape[min(Int(f.rounded()), u.shape.count - 1)])
        var rings: [ClickRing] = []
        if cursor.clickEffect != .none, !d.clicks.isEmpty {
            let dur = max(cursor.clickDuration, 0.05)
            // A click whose time is the frame time must exist on that frame.
            // Source→output time conversion leaves a few 1e-14 of error, so an
            // exact comparison hides the first tick of every ripple.
            let eps = 1e-6
            var lo = 0, hi = d.clicks.count
            while lo < hi { let m = (lo + hi) / 2; if d.clicks[m].t <= t - dur + eps { lo = m + 1 } else { hi = m } }
            var i = lo
            // SMOOTHNESS: reserve once. `evaluate` runs for every sub-frame of
            // every frame; the ring list is the one array that grows there.
            rings.reserveCapacity(8)
            while i < d.clicks.count, d.clicks[i].t <= t + eps {
                rings.append(ClickRing(position: SIMD2(d.clicks[i].x, d.clicks[i].y), progress: Float(clamp((t - d.clicks[i].t) / dur, 0, 1))))
                i += 1
            }
            // Cap alive ripples: rapid clicking cannot fan out past 8 feeds.
            if rings.count > 8 { rings = Array(rings.suffix(8)) }
        }
        // webcam crop: face-aware or centered square
        let ar = max(d.webcamAspect, 0.1)
        var ch: Float = 1, cx: Float = 0.5, cy: Float = 0.5
        let layoutKind = d.layout.kind(at: t), layout = d.layout.sample(at: t)
        if layoutSettings[layoutKind].autoFrame, !d.face.isEmpty {
            let fp = t * faceGridRate, i0 = min(Int(fp), d.face.count - 1), i1 = min(i0 + 1, d.face.count - 1)
            let fc = d.face[i0] + (d.face[i1] - d.face[i0]) * Float(fp - Double(i0))
            cx = fc.x; cy = fc.y; ch = cf(fc.z, 0.25, 1)
        }
        let rect = layout.cameraRect
        let targetAspect = rect.z > 0 && rect.w > 0 ? rect.z / rect.w * Float(style.aspectRatio) : 1
        let cropRatio = max(targetAspect / ar, 0.01)
        ch = min(ch, 1 / cropRatio)
        let cw = min(ch * cropRatio, 1)
        let crop = SIMD4<Float>(cf(cx - cw / 2, 0, 1 - cw), cf(cy - ch / 2, 0, 1 - ch), cw, ch)
        let emphasis = Emphasis.evaluate(overlays: overlays, autoMasks: d.autoMasks, sourceTime: sourceTime,
                                         cursor: pos, sourceSize: d.sourceSize)
        // SMOOTHNESS: captions are sorted by start — binary search instead of a
        // linear scan that ran for every sub-frame of every frame.
        var caption: CaptionChunk?
        if !d.captions.isEmpty {
            var lo = 0, hi = d.captions.count - 1
            while lo < hi {
                let mid = (lo + hi + 1) / 2
                if d.captions[mid].start <= t { lo = mid } else { hi = mid - 1 }
            }
            let c = d.captions[lo]
            if t >= c.start, t < c.end { caption = c }
        }
        let smartRect = d.crop.evaluate(at: t)
        // `crop` above is the webcam UV rect; this is the source-pixel screen crop.
        let screenCrop = smartRect.width > 1 && smartRect.height > 1 ? smartRect : .zero
        return FrameState(cameraCenter: cam, cameraScale: scale, cameraTilt: tilt, cropRect: screenCrop,
                           crop: viewportCrop,
                          cursor: cs, clickFX: rings, webcamCrop: crop,
                           sourceTime: sourceTime, layout: layout, layoutKind: layoutKind,
                          webcamCorner: d.placement.corner(at: t), webcamOpacity: d.placement.visibility(at: t),
                          caption: caption, emphasis: emphasis)
    }
}
