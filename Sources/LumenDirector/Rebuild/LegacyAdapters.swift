import Foundation
import LumenCore
import LumenProject

// MARK: - Legacy adapters (migration seam only)
//
// Thin value-type adapters that give the existing enum-namespace
// implementations the Rebuild interfaces above, with EXACTLY today's
// semantics — including today's known-dead parameter paths, which are
// passed through honestly and flagged, never silently "fixed" here.
// Each adapter exists because plan.md §7.2 requires interface contracts
// before deletion and §7.3 requires a test-double justification for a
// protocol: the contract-test stubs are the second implementations, and
// these adapters are deleted (not kept) once a stage is rewritten
// behind its interface. No adapter adds behaviour of its own.

/// Wraps `ZoomPlanner.plan` (Planner.swift:225).
public struct LegacyZoomPlanner: ZoomPlanProvider {
    public init() {}

    public func plan(_ input: ZoomPlanInput) -> PlannedZooms {
        // NOTE (DECISION.md kill-list): `typing`, `activity` and
        // `activityShots` are never read inside ZoomPlanner.plan today;
        // Director.derive passes [] for the first two (Director.swift:268).
        // Passed through verbatim so adapter behaviour == legacy behaviour.
        let planned = ZoomPlanner.plan(
            events: input.evidence.events, ax: input.evidence.ax,
            typing: input.evidence.typing, activity: input.evidence.activity,
            src: input.evidence.source, p: input.camera, tm: input.timeMap,
            avoid: UserOverridePolicy.avoidRanges(manual: input.manual),
            markers: input.evidence.markers, crop: input.crop,
            canvasAspect: input.canvasAspect)
        return PlannedZooms(
            segments: planned.segments,
            follow: planned.follow.mapValues { path in path.map { FollowSample(t: $0.t, c: $0.p) } },
            kinds: planned.kinds.mapValues { SceneIntentKind($0) },
            protectedVisualIDs: planned.protectedVisual)
    }
}

/// Wraps `CursorPipeline.run` (Cursor.swift:6). Single legacy call site
/// today: Director.swift:292.
public struct LegacyCursorPipeline: CursorTrackProvider {
    public init() {}

    public func run(_ input: CursorInput) -> (track: CursorTrack, clicks: [ClickFX]) {
        let result = CursorPipeline.run(events: input.events, taps: input.taps,
                                        st: input.style, tm: input.timeMap, src: input.source)
        return (track: result.0, clicks: result.1)
    }
}

/// Wraps the full `CameraSolver.solve` overload (Camera.swift:42).
public struct LegacyCameraSolver: CameraTrackProvider {
    public init() {}

    public func solve(_ input: CameraSolveInput, cancelled: @escaping @Sendable () -> Bool) -> CameraTrack? {
        CameraSolver.solve(
            zoom: input.segments, tm: input.timeMap, cursor: input.cursor,
            p: input.params, src: input.sourceSize, outDur: input.outputDuration,
            loop: input.loop, crop: input.viewportCrop, aspect: input.aspect,
            kinds: input.kinds.mapValues { $0.zoomPlannerKind() },
            protectedVisual: input.protectedVisualIDs,
            framingCanvasAspect: input.framingCanvasAspect,
            follow: input.follow.mapValues { path in path.map { (t: $0.t, c: $0.c) } },
            cancelled: cancelled)
    }
}

/// Wraps `LayoutSolver.spans` + `LayoutSolver.solve` (Layout.swift:109,133),
/// the exact pair Director.derive calls at Director.swift:327-334.
public struct LegacyLayoutSolver: LayoutTrackProvider {
    public init() {}

    public func solve(_ input: LayoutSolveInput) -> LayoutTrack {
        let spans = LayoutSolver.spans(input.timeline, input.timeMap,
                                       hasWebcam: input.timeline.webcam != nil)
        return LayoutSolver.solve(
            input.timeline, spans: spans.spans, fallback: spans.fallback,
            src: input.sourceSize, webcamAspect: input.webcamAspect,
            placement: input.placement, outDur: input.outputDuration,
            cropAt: input.cropAt, fillFollow: input.fillFollow)
    }
}
