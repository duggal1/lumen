import Foundation
import Testing
import LumenCore
import LumenProject
@testable import LumenDirector

// MARK: - DirectorRebuildContractTests (Track 9 draft, plan.md §7)
//
// Contract tests for the Rebuild interfaces in
// Sources/LumenDirector/Rebuild/. The stub providers below are the
// second implementations that justify the stage protocols under the
// §7.3 over-engineering kill-list (protocol with one implementation and
// no test double = delete). They are deterministic constants, so every
// assertion here is about the PIPELINE and POLICY contracts — stage
// order, cancellation, determinism (§5.1), zero-float settle (§5.2),
// user-override supremacy (§5.4) — not about stub trivia. Legacy-adapter
// smokes at the end pin the adapters to today's behaviour.

private let manualID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
private let autoID = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
private let suppressedID = UUID(uuidString: "00000000-0000-0000-0000-000000000003")!

private struct StubPlanner: ZoomPlanProvider {
    var segments: [ZoomSegment]
    func plan(_ input: ZoomPlanInput) -> PlannedZooms {
        PlannedZooms(segments: segments, kinds: Dictionary(uniqueKeysWithValues: segments.map { ($0.id, SceneIntentKind.click) }))
    }
}

private struct StubCursor: CursorTrackProvider {
    func run(_ input: CursorInput) -> (track: CursorTrack, clicks: [ClickFX]) {
        var track = CursorTrack(count: 3)
        track.x = [320, 320, 320]; track.y = [240, 240, 240]
        return (track: track, clicks: [])
    }
}

private struct StubCamera: CameraTrackProvider {
    func solve(_ input: CameraSolveInput, cancelled: @escaping @Sendable () -> Bool) -> CameraTrack? {
        guard !cancelled() else { return nil }
        return CameraTrack(count: 2, rate: 480)
    }
}

private struct StubLayout: LayoutTrackProvider {
    func solve(_ input: LayoutSolveInput) -> LayoutTrack {
        LayoutTrack(rate: 120, samples: [.full, .full], spans: [], fallback: .screenOnly)
    }
}

@Suite struct DirectorRebuildContractTests {
    private func source() -> SourceInfo {
        SourceInfo(width: 640, height: 480, fps: 60, duration: 4, backingScale: 1, originX: 0, originY: 0)
    }

    private func evidence() -> DirectorEvidence {
        DirectorEvidence(events: [], source: source())
    }

    private func timeline(manual: [ZoomSegment] = [], suppressedAuto: [String] = []) -> Timeline {
        var tl = Timeline(duration: 4)
        tl.zoom = manual
        tl.suppressedAuto = suppressedAuto
        return tl
    }

    private func segment(id: UUID, start: Double, scale: Double, origin: Origin) -> ZoomSegment {
        ZoomSegment(id: id, start: start, end: start + 1, scale: scale, focus: .fixed(x: 0.5, y: 0.5), origin: origin)
    }

    private func pipeline(plannerSegments: [ZoomSegment]) -> DirectorRebuildPipeline {
        DirectorRebuildPipeline(planner: StubPlanner(segments: plannerSegments),
                                cursor: StubCursor(), camera: StubCamera(), layout: StubLayout())
    }

    // MARK: Determinism (§5.1)

    @Test func pipelineIsDeterministic() throws {
        let manual = segment(id: manualID, start: 1, scale: 2, origin: .manual)
        let pipeline = pipeline(plannerSegments: [segment(id: autoID, start: 2, scale: 1.8, origin: .auto)])
        let tl = timeline(manual: [manual])
        let first = try #require(pipeline.deriveCore(evidence: evidence(), timeline: tl))
        let second = try #require(pipeline.deriveCore(evidence: evidence(), timeline: tl))
        #expect(first == second)
        #expect(first.zooms.map(\.id) == [manualID, autoID])
    }

    @Test func cancellationAbortsBeforeCamera() {
        let pipeline = pipeline(plannerSegments: [])
        let cancelled = pipeline.deriveCore(evidence: evidence(), timeline: timeline(), cancelled: { true })
        #expect(cancelled == nil)
    }

    // MARK: Zero-float settle hooks (§5.2)

    @Test func snapToRestInsideEpsilonIsExact() {
        let snapped = SettlePolicy.snapToRest(value: 1.0 + 5e-4, velocity: 5e-3, target: 1.0)
        #expect(snapped.value == 1.0)
        #expect(snapped.velocity == 0.0)
    }

    @Test func snapToRestOutsideEpsilonIsUnchanged() {
        let kept = SettlePolicy.snapToRest(value: 1.0 + 1e-2, velocity: 0.0, target: 1.0)
        #expect(kept.value == 1.0 + 1e-2)
        let moving = SettlePolicy.snapToRest(value: 1.0, velocity: 1.0, target: 1.0)
        #expect(moving.value == 1.0)
        #expect(moving.velocity == 1.0)
    }

    @Test func snapToRestNeverInventsAPositionForNonFiniteInput() {
        let nan = SettlePolicy.snapToRest(value: .nan, velocity: 0, target: 1.0)
        #expect(nan.value.isNaN)
        #expect(SettlePolicy.frozenOrAnchor(value: .infinity, anchor: 3) == .infinity)
    }

    @Test func stationaryFreezeReturnsAnchorBitExactly() {
        let frozen = SettlePolicy.frozenOrAnchor(position: SIMD2<Double>(100, 200),
                                                 anchor: SIMD2<Double>(100 + 5e-7, 200 - 5e-7))
        #expect(frozen == SIMD2<Double>(100 + 5e-7, 200 - 5e-7))
        let moved = SettlePolicy.frozenOrAnchor(position: SIMD2<Double>(101, 200),
                                                anchor: SIMD2<Double>(100, 200))
        #expect(moved == SIMD2<Double>(101, 200))
    }

    // MARK: User-override supremacy (§5.4)

    @Test func manualSegmentSurvivesVerbatimAndWinsIdCollision() throws {
        let manual = segment(id: manualID, start: 1, scale: 2.0, origin: .manual)
        // Planner (hostile/buggy) emits an auto segment reusing the manual id.
        let impostor = segment(id: manualID, start: 1, scale: 9.0, origin: .auto)
        let pipeline = pipeline(plannerSegments: [impostor])
        let core = try #require(pipeline.deriveCore(evidence: evidence(), timeline: timeline(manual: [manual])))
        #expect(core.zooms == [manual])
    }

    @Test func suppressedAutoSegmentNeverResurrects() throws {
        let suppressed = segment(id: suppressedID, start: 1, scale: 2.0, origin: .auto)
        let pipeline = pipeline(plannerSegments: [suppressed])
        let tl = timeline(suppressedAuto: [suppressedID.uuidString])
        let core = try #require(pipeline.deriveCore(evidence: evidence(), timeline: tl))
        #expect(core.zooms.isEmpty)
    }

    @Test func mergeIsOrderIndependent() {
        let a = segment(id: autoID, start: 2, scale: 1.8, origin: .auto)
        let b = segment(id: suppressedID, start: 1, scale: 2.0, origin: .auto)
        let manual = segment(id: manualID, start: 1, scale: 2.0, origin: .manual)
        #expect(UserOverridePolicy.merge(manual: [manual], auto: [a, b], suppressedIDs: [])
                == UserOverridePolicy.merge(manual: [manual], auto: [b, a], suppressedIDs: []))
        #expect(UserOverridePolicy.avoidRanges(manual: [manual]) == [1.0...2.0])
    }

    // MARK: Legacy adapter smokes (characterisation pins)

    @Test func legacyPlannerWithNoEvidencePlansNothingDeterministically() {
        let input = ZoomPlanInput(evidence: evidence(), timeMap: TimeMap(sourceDuration: 4),
                                  camera: CameraParams(), manual: [], suppressedAutoIDs: [])
        let planner = LegacyZoomPlanner()
        #expect(planner.plan(input).segments.isEmpty)
        #expect(planner.plan(input) == planner.plan(input))
    }

    @Test func legacyCursorWithNoEventsIsStationaryAndClickFree() {
        let input = CursorInput(events: [], taps: [], style: CursorStyle(),
                                timeMap: TimeMap(sourceDuration: 4), source: source())
        let result = LegacyCursorPipeline().run(input)
        #expect(!result.track.x.isEmpty)
        #expect(result.clicks.isEmpty)
        // Zero-float through the real pipeline: no events => bit-constant track.
        #expect(result.track.x.allSatisfy { $0 == result.track.x[0] })
        #expect(result.track.y.allSatisfy { $0 == result.track.y[0] })
    }

    @Test func legacyCameraAndLayoutAdaptersProduceTracks() throws {
        let tl = timeline()
        let cursorTrack = CursorTrack(count: 10)
        let camera = LegacyCameraSolver().solve(CameraSolveInput(
            segments: [], follow: [:], kinds: [:], protectedVisualIDs: [],
            cursor: cursorTrack, timeMap: tl.timeMap, params: CameraParams(),
            sourceSize: SIMD2<Double>(640, 480), outputDuration: 4, loop: nil,
            viewportCrop: DenseCropTrack(), aspect: 640.0 / 480.0, framingCanvasAspect: nil),
                                                cancelled: { false })
        #expect(try #require(camera).nx.count >= 2)

        let layout = LegacyLayoutSolver().solve(LayoutSolveInput(
            timeline: tl, timeMap: tl.timeMap, sourceSize: SIMD2<Double>(640, 480),
            webcamAspect: 16.0 / 9, placement: PlacementTrack(), outputDuration: 4))
        #expect(!layout.samples.isEmpty)
    }
}
