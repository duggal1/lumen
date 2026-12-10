import Foundation
import LumenCore
import LumenProject

// MARK: - Rebuild boundary (Track 9 blueprint, plan.md §7)
//
// These are the explicit interfaces between the rebuilt Director stages:
// Planner (judgments) -> Cursor -> Camera -> Layout. Recordly-derived
// concepts behind them are clean-room reimplementations (plan.md §2.4
// posture A): behaviours and curve parameters only, no copied source.
//
// Every input is a value type. No stage reaches into another stage's
// internals, reads the wall clock, performs I/O, or holds mutable state
// between calls. Determinism law (plan.md §5.1): same input value in,
// bit-identical output value out, at any evaluation rate.

/// Everything the offline Director stages may read, bundled once.
/// Supersedes `DirectorInput` (Director.swift:21) as the stage-facing
/// evidence type; `init(_:)`/`directorInput()` are the migration bridge
/// and are deleted when callers construct evidence directly.
public struct DirectorEvidence: Sendable {
    public var events: [InputEvent]
    public var source: SourceInfo
    public var vad: [ClosedRange<Double>]
    public var ax: [AXFrame]
    public var face: [FaceSample]
    public var webcamAspect: Float
    public var activity: [ActivityPoint]
    public var activityGrids: [ActivityGrid]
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
        self.viewportSamples = viewportSamples; self.transcript = transcript; self.ocr = ocr
        self.personMask = personMask; self.typing = typing; self.markers = markers
    }

    public init(_ input: DirectorInput) {
        self.init(events: input.events, source: input.source, vad: input.vad, ax: input.ax,
                  face: input.face, webcamAspect: input.webcamAspect, activity: input.activity,
                  activityGrids: input.activityGrids, viewportSamples: input.viewportSamples,
                  transcript: input.transcript, ocr: input.ocr, personMask: input.personMask,
                  typing: input.typing, markers: input.markers)
    }

    public func directorInput() -> DirectorInput {
        DirectorInput(events: events, source: source, vad: vad, ax: ax, face: face,
                      webcamAspect: webcamAspect, activity: activity, activityGrids: activityGrids,
                      viewportSamples: viewportSamples, transcript: transcript, ocr: ocr,
                      personMask: personMask, typing: typing, markers: markers)
    }
}

/// Planner intent provenance, public mirror of the internal
/// `ZoomPlanner.IntentKind`. Carried per segment so the camera solver —
/// and the §5.3 precision/recall measurement — never has to guess why a
/// zoom exists.
public enum SceneIntentKind: Sendable, Equatable {
    case click, typing, visual, marker, dialog

    init(_ kind: ZoomPlanner.IntentKind) {
        switch kind {
        case .click: self = .click
        case .typing: self = .typing
        case .visual: self = .visual
        case .marker: self = .marker
        case .dialog: self = .dialog
        }
    }

    func zoomPlannerKind() -> ZoomPlanner.IntentKind {
        switch self {
        case .click: return .click
        case .typing: return .typing
        case .visual: return .visual
        case .marker: return .marker
        case .dialog: return .dialog
        }
    }
}

/// One follow-path sample in OUTPUT seconds, source-normalised coords.
public struct FollowSample: Sendable, Equatable {
    public var t: Double
    public var c: SIMD2<Double>
    public init(t: Double, c: SIMD2<Double>) { self.t = t; self.c = c }
}

/// Planner output. `segments` are AUTO segments only; merging with the
/// user's manual segments (and applying suppressions) is the caller's
/// job via `UserOverridePolicy`, never the planner's.
public struct PlannedZooms: Sendable, Equatable {
    public var segments: [ZoomSegment] = []
    public var follow: [UUID: [FollowSample]] = [:]
    public var kinds: [UUID: SceneIntentKind] = [:]
    public var protectedVisualIDs: Set<UUID> = []
    public init(segments: [ZoomSegment] = [], follow: [UUID: [FollowSample]] = [:],
                kinds: [UUID: SceneIntentKind] = [:], protectedVisualIDs: Set<UUID> = []) {
        self.segments = segments; self.follow = follow; self.kinds = kinds
        self.protectedVisualIDs = protectedVisualIDs
    }
}

public struct ZoomPlanInput: Sendable {
    public var evidence: DirectorEvidence
    public var timeMap: TimeMap
    public var camera: CameraParams
    /// User-owned segments, verbatim. The planner must treat the spans
    /// they occupy as avoid-ranges, never as editable input (§5.4).
    public var manual: [ZoomSegment]
    /// `Timeline.suppressedAuto` as a set (uuidString ids the user deleted).
    public var suppressedAutoIDs: Set<String>
    public var crop: ViewportCropTrack?
    public var canvasAspect: Double?
    public init(evidence: DirectorEvidence, timeMap: TimeMap, camera: CameraParams,
                manual: [ZoomSegment], suppressedAutoIDs: Set<String>,
                crop: ViewportCropTrack? = nil, canvasAspect: Double? = nil) {
        self.evidence = evidence; self.timeMap = timeMap; self.camera = camera
        self.manual = manual; self.suppressedAutoIDs = suppressedAutoIDs
        self.crop = crop; self.canvasAspect = canvasAspect
    }
}

/// Stage 1 — where/when judgments (plan.md §5.3, §5.4). Implementations
/// must be pure and deterministic; measurement hooks (kinds, follow) are
/// part of the output so accuracy gates can be scored without re-running
/// the planner.
public protocol ZoomPlanProvider: Sendable {
    func plan(_ input: ZoomPlanInput) -> PlannedZooms
}

public struct CursorInput: Sendable {
    public var events: [InputEvent]
    public var taps: [TapIndicator]
    public var style: CursorStyle
    public var timeMap: TimeMap
    public var source: SourceInfo
    public init(events: [InputEvent], taps: [TapIndicator], style: CursorStyle,
                timeMap: TimeMap, source: SourceInfo) {
        self.events = events; self.taps = taps; self.style = style
        self.timeMap = timeMap; self.source = source
    }
}

/// Stage 2 — cursor reconstruction. Zero-float law (plan.md §5.2) is a
/// contract here: a stationary pointer bakes a bit-constant track.
public protocol CursorTrackProvider: Sendable {
    func run(_ input: CursorInput) -> (track: CursorTrack, clicks: [ClickFX])
}

public struct CameraSolveInput: Sendable {
    public var segments: [ZoomSegment]
    public var follow: [UUID: [FollowSample]]
    public var kinds: [UUID: SceneIntentKind]
    public var protectedVisualIDs: Set<UUID>
    public var cursor: CursorTrack
    public var timeMap: TimeMap
    public var params: CameraParams
    public var sourceSize: SIMD2<Double>
    public var outputDuration: Double
    public var loop: Double?
    public var viewportCrop: DenseCropTrack
    public var aspect: Double?
    public var framingCanvasAspect: Double?
    public init(segments: [ZoomSegment], follow: [UUID: [FollowSample]],
                kinds: [UUID: SceneIntentKind], protectedVisualIDs: Set<UUID>,
                cursor: CursorTrack, timeMap: TimeMap, params: CameraParams,
                sourceSize: SIMD2<Double>, outputDuration: Double, loop: Double?,
                viewportCrop: DenseCropTrack, aspect: Double?,
                framingCanvasAspect: Double?) {
        self.segments = segments; self.follow = follow; self.kinds = kinds
        self.protectedVisualIDs = protectedVisualIDs; self.cursor = cursor
        self.timeMap = timeMap; self.params = params; self.sourceSize = sourceSize
        self.outputDuration = outputDuration; self.loop = loop
        self.viewportCrop = viewportCrop; self.aspect = aspect
        self.framingCanvasAspect = framingCanvasAspect
    }
}

/// Stage 3 — analytic camera solve (plan.md §3.1–3.4), evaluated from
/// segment data, never frame-integrated. Returns nil only when
/// `cancelled` fires; every other input yields a track (possibly the
/// identity 2-sample track for empty/invalid input, matching
/// `CameraSolver` today).
public protocol CameraTrackProvider: Sendable {
    func solve(_ input: CameraSolveInput, cancelled: @escaping @Sendable () -> Bool) -> CameraTrack?
}

/// Layout stage input. `timeline` is carried whole ONLY as the migration
/// contract (current `LayoutSolver.solve` reads style/layoutSettings/
/// webcam from it); narrowing it to the three fields Layout actually
/// reads is migration step 4 in DECISION.md. `placement` is computed by
/// the layout module's placement sub-stage from camera+cursor (today:
/// `WebcamPlacement.solve`, Director.swift:325) and handed in here.
public struct LayoutSolveInput {
    public var timeline: Timeline
    public var timeMap: TimeMap
    public var sourceSize: SIMD2<Double>
    public var webcamAspect: Double
    public var placement: PlacementTrack
    public var outputDuration: Double
    public var cropAt: (@Sendable (Double) -> PxRect)?
    public var fillFollow: Bool
    public init(timeline: Timeline, timeMap: TimeMap, sourceSize: SIMD2<Double>,
                webcamAspect: Double, placement: PlacementTrack, outputDuration: Double,
                cropAt: (@Sendable (Double) -> PxRect)? = nil, fillFollow: Bool = false) {
        self.timeline = timeline; self.timeMap = timeMap; self.sourceSize = sourceSize
        self.webcamAspect = webcamAspect; self.placement = placement
        self.outputDuration = outputDuration; self.cropAt = cropAt; self.fillFollow = fillFollow
    }
}

/// Stage 4 — framing spans (plan.md §3.8). Pure; zero-float applies to
/// the layout spring exactly as to camera/cursor.
public protocol LayoutTrackProvider: Sendable {
    func solve(_ input: LayoutSolveInput) -> LayoutTrack
}
