import Foundation
import LumenCore
import LumenProject

/// Output of the four rebuilt stages composed. Deliberately NOT a
/// `DerivedTracks`: speed-ramps, viewport crop, cues/duck, face framing,
/// captions, masks and shortcut pills are sibling stages that Director
/// composition owns outside this core (DECISION.md §3) — smuggling them
/// back in here would recreate the Director.swift god-function.
public struct DerivedCore: Sendable, Equatable {
    public var zooms: [ZoomSegment]
    public var cursor: CursorTrack
    public var clicks: [ClickFX]
    public var camera: CameraTrack
    public var layout: LayoutTrack
    public init(zooms: [ZoomSegment], cursor: CursorTrack, clicks: [ClickFX],
                camera: CameraTrack, layout: LayoutTrack) {
        self.zooms = zooms; self.cursor = cursor; self.clicks = clicks
        self.camera = camera; self.layout = layout
    }
}

/// Stateless composition of the four stage interfaces, in data-flow
/// order: Planner -> Cursor -> Camera -> Layout (cursor precedes camera
/// because camera follow reads the baked cursor track; placement is an
/// input to Layout, computed by the layout module from camera+cursor).
///
/// This replaces the stage-chaining half of `Director.deriveCancellable`
/// (Director.swift:204-334). It holds no cache and no mutable state:
/// per-stage caching (`DeriveCache`, Director.swift:54) stays an
/// optimisation layered outside until profiling justifies it (§7.3).
/// Pure and deterministic: equal inputs yield equal `DerivedCore`s.
/// Returns nil only on cancellation (camera stage reports it).
public struct DirectorRebuildPipeline: Sendable {
    public var planner: any ZoomPlanProvider
    public var cursor: any CursorTrackProvider
    public var camera: any CameraTrackProvider
    public var layout: any LayoutTrackProvider

    public init(planner: any ZoomPlanProvider, cursor: any CursorTrackProvider,
                camera: any CameraTrackProvider, layout: any LayoutTrackProvider) {
        self.planner = planner; self.cursor = cursor; self.camera = camera; self.layout = layout
    }

    public func deriveCore(evidence: DirectorEvidence, timeline: Timeline,
                           crop: ViewportCropTrack? = nil,
                           viewportCrop: DenseCropTrack = DenseCropTrack(),
                           placement: PlacementTrack = PlacementTrack(),
                           cancelled: @escaping @Sendable () -> Bool = { false }) -> DerivedCore? {
        guard !cancelled() else { return nil }
        let manual = timeline.zoom.filter { $0.origin == .manual }
        let suppressed = Set(timeline.suppressedAuto)
        let planned = planner.plan(ZoomPlanInput(
            evidence: evidence, timeMap: timeline.timeMap, camera: timeline.camera,
            manual: manual, suppressedAutoIDs: suppressed,
            crop: crop, canvasAspect: timeline.style.aspectRatio))
        // §5.4 supremacy is enforced HERE, once, for every planner —
        // planners emit auto segments only and cannot resurrect user edits.
        let zooms = UserOverridePolicy.merge(manual: manual, auto: planned.segments,
                                             suppressedIDs: suppressed)
        let cursorOut = cursor.run(CursorInput(
            events: evidence.events, taps: timeline.overlays.taps, style: timeline.cursor,
            timeMap: timeline.timeMap, source: evidence.source))
        guard !cancelled() else { return nil }
        let size = SIMD2(Double(evidence.source.width), Double(evidence.source.height))
        // Same aspect law as Director.swift:317: camera clamps against the
        // drawn crop aspect, never the canvas aspect.
        let drawAspect = size.x / max(size.y, 1.0)
        guard let cameraTrack = camera.solve(CameraSolveInput(
            segments: zooms, follow: planned.follow, kinds: planned.kinds,
            protectedVisualIDs: planned.protectedVisualIDs, cursor: cursorOut.track,
            timeMap: timeline.timeMap, params: timeline.camera, sourceSize: size,
            outputDuration: timeline.timeMap.outputDuration, loop: timeline.cursor.loop,
            viewportCrop: viewportCrop, aspect: drawAspect,
            framingCanvasAspect: timeline.webcam == nil ? timeline.style.aspectRatio : nil),
                                             cancelled: cancelled) else { return nil }
        let layoutTrack = layout.solve(LayoutSolveInput(
            timeline: timeline, timeMap: timeline.timeMap, sourceSize: size,
            webcamAspect: Double(evidence.webcamAspect), placement: placement,
            outputDuration: timeline.timeMap.outputDuration))
        return DerivedCore(zooms: zooms, cursor: cursorOut.track, clicks: cursorOut.clicks,
                           camera: cameraTrack, layout: layoutTrack)
    }
}
