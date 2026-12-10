import Foundation
import Testing
@testable import LumenDirector

/// Clean-room port vectors for `ZoomSuggestionEngine` (A03). Input/output
/// shapes follow Recordly's zoomSuggestionUtils behaviour (HEAD
/// 36747d7ab60585644a2ef4215904d98537865e9f) with Lumen-explicit timing
/// parameters (entry 0.2 s, hold 0.2 s, exit 0.286 s unless a vector says
/// otherwise), so every expected bound is plain arithmetic from those
/// parameters. Synthetic vectors only — no real-footage claim.
@Suite struct ZoomSuggestionEngineTests {
    private func click(_ t: Double, _ x: Double = 0.5, _ y: Double = 0.5,
                       release: Double? = nil, strength: Double = 900) -> ZoomSuggestionClick {
        ZoomSuggestionClick(center: t, release: release ?? t, focusX: x, focusY: y, strength: strength)
    }

    private func suggest(_ clicks: [ZoomSuggestionClick], total: Double = 30,
                         clips: [ZoomSuggestionClip] = [], reserved: [(start: Double, end: Double)] = [],
                         entry: Double = 0.2, hold: Double = 0.2, exit: Double = 0.286,
                         telemetry: Int? = nil, singleNonClick: Bool = false,
                         spatialSplit: Double? = nil) -> ZoomSuggestionResult {
        ZoomSuggestionEngine.suggest(clicks: clicks, clips: clips, totalTimeline: total,
                                     reservedSpans: reserved, entry: entry, hold: hold, exit: exit,
                                     telemetrySampleCount: telemetry,
                                     singleNonClickSample: singleNonClick, spatialSplit: spatialSplit)
    }

    @Test func singleClickUsesOneSecondLeadIn() {
        let r = suggest([click(5)])
        #expect(r.status == .ok && r.suggestions.count == 1)
        #expect(abs(r.suggestions[0].start - 4.0) < 1e-9)
        #expect(abs(r.suggestions[0].end - 5.486) < 1e-9)
    }

    @Test func entryLongerThanOneSecondExtendsLeadIn() {
        let r = suggest([click(5)], entry: 1.3)
        #expect(abs(r.suggestions[0].start - 3.7) < 1e-9)
    }

    @Test func mergesClicksWithinGapFromRelease() {
        let r = suggest([click(4), click(6.499)])
        #expect(r.suggestions.count == 1)
        #expect(abs(r.suggestions[0].start - 3.0) < 1e-9)
        #expect(abs(r.suggestions[0].end - 6.985) < 1e-9)
    }

    @Test func splitsClicksBeyondGapFromRelease() {
        let r = suggest([click(3), click(5.501)])
        #expect(r.suggestions.count == 2)
        #expect(abs(r.suggestions[0].start - 2.0) < 1e-9)
        #expect(abs(r.suggestions[0].end - 3.486) < 1e-9)
        #expect(r.suggestions[1].start >= r.suggestions[0].end - 1e-9)
        #expect(abs(r.suggestions[1].start - 4.501) < 1e-9)
    }

    @Test func chainsThreeClicksIntoOneTrack() {
        let r = suggest([click(0), click(2), click(4)])
        #expect(r.suggestions.count == 1)
        #expect(r.suggestions[0].start == 0)
        #expect(abs(r.suggestions[0].end - 4.486) < 1e-9)
    }

    @Test func longPressHoldsThroughRelease() {
        let r = suggest([click(2, release: 14)])
        #expect(r.suggestions.count == 1)
        #expect(abs(r.suggestions[0].start - 1.0) < 1e-9)
        #expect(abs(r.suggestions[0].end - 14.286) < 1e-9)
    }

    @Test func strongestClickOwnsFocus() {
        let r = suggest([click(5, 0.2, 0.3, strength: 900), click(5.5, 0.6, 0.4, strength: 1500)])
        #expect(r.suggestions.count == 1)
        #expect(r.suggestions[0].focusX == 0.6 && r.suggestions[0].focusY == 0.4)
    }

    @Test func reservedSpansClampBlockEdges() {
        // Raw block is [4.0, 5.486]; the 5.4 span start clamps the exit,
        // the 4.5 span end (<= first click) clamps the lead-in.
        let r = suggest([click(5)], reserved: [(4, 4.5), (5.4, 5.6)])
        #expect(r.suggestions.count == 1)
        #expect(abs(r.suggestions[0].start - 4.5) < 1e-9)
        #expect(abs(r.suggestions[0].end - 5.4) < 1e-9)
    }

    @Test func clusterOverlappingReservedSpanIsDropped() {
        #expect(suggest([click(5)], reserved: [(4, 6)]).status == .noSlots)
        #expect(suggest([click(2, release: 14)], reserved: [(10, 11)]).status == .noSlots)
    }

    @Test func leftTrimmedClipProjectsRetainedClickOnly() {
        // Binary-clean numbers: click at source 8.0 in a clip starting at
        // source 6.0 projects to timeline 2.0 exactly.
        let clip = ZoomSuggestionClip(timelineStart: 0, timelineEnd: 3.712, sourceStart: 6.0, sourceEnd: 9.7)
        let r = suggest([click(2), click(8, 0.6, 0.4), click(12)], total: 3.712, clips: [clip])
        #expect(r.status == .ok && r.suggestions.count == 1)
        #expect(abs(r.suggestions[0].start - 1.0) < 1e-9)
        #expect(abs(r.suggestions[0].end - 2.486) < 1e-9)
        #expect(r.suggestions[0].focusX == 0.6 && r.suggestions[0].focusY == 0.4)
    }

    @Test func clipSpeedScalesProjectedTimes() {
        let clip = ZoomSuggestionClip(timelineStart: 1, timelineEnd: 5, sourceStart: 4, sourceEnd: 12, speed: 2)
        let r = suggest([click(8)], total: 5, clips: [clip])
        #expect(r.suggestions.count == 1)
        #expect(abs(r.suggestions[0].start - 2.0) < 1e-9)
        #expect(abs(r.suggestions[0].end - 3.486) < 1e-9)
    }

    @Test func reorderedAndDuplicatedSourceProjectsIndependently() {
        let clips = [
            ZoomSuggestionClip(timelineStart: 4, timelineEnd: 6, sourceStart: 8, sourceEnd: 10),
            ZoomSuggestionClip(timelineStart: 2, timelineEnd: 4, sourceStart: 2, sourceEnd: 4),
            ZoomSuggestionClip(timelineStart: 0, timelineEnd: 2, sourceStart: 8, sourceEnd: 10),
        ]
        let r = suggest([click(3, 0.3, 0.5, release: 3.05), click(9, 0.7, 0.5, release: 9.05)],
                        total: 6, clips: clips, exit: 1.0)
        #expect(r.suggestions.count == 3)
        #expect(r.suggestions.map { $0.focusX } == [0.7, 0.3, 0.7])
        #expect(r.suggestions.map { $0.start } == [0, 2, 4])
        #expect(r.suggestions.map { $0.end } == [2, 4, 6])
    }

    @Test func clickOutsideKeptIntervalProducesNoSuggestion() {
        let clip = ZoomSuggestionClip(timelineStart: 0, timelineEnd: 3, sourceStart: 3, sourceEnd: 6)
        let r = suggest([click(1), click(6)], total: 3, clips: [clip])
        #expect(r.status == .noInteractions && r.suggestions.isEmpty)
    }

    @Test func statusesAreExplicitNeverFabricated() {
        #expect(suggest([click(5)], total: 0).status == .noSlots)
        #expect(suggest([], telemetry: 0).status == .noTelemetry)
        #expect(suggest([], telemetry: 1, singleNonClick: true).status == .noTelemetry)
        #expect(suggest([], telemetry: 5).status == .noInteractions)
        #expect(suggest([click(.nan)]).status == .noInteractions)
        #expect(suggest([ZoomSuggestionClick(center: 5, release: 5, focusX: 2, focusY: 0.5)]).status == .noInteractions)
    }

    @Test func blockClampsToTimelineBoundaries() {
        let r = suggest([click(0.2)], total: 1)
        #expect(r.suggestions[0].start == 0)
        #expect(r.suggestions[0].end <= 1.0)
    }

    @Test func spatialSplitReaimsDistantRapidClick() {
        let merged = suggest([click(5, 0.2, 0.5), click(6, 0.85, 0.65)])
        #expect(merged.suggestions.count == 1)
        let split = suggest([click(5, 0.2, 0.5), click(6, 0.85, 0.65)], spatialSplit: 0.35)
        #expect(split.suggestions.count == 2)
    }

    @Test func duplicateTimestampsCollapseToOneCluster() {
        let r = suggest([click(5), click(5), click(5.016), click(5.033)])
        #expect(r.suggestions.count == 1)
        #expect(abs(r.suggestions[0].start - 4.0) < 1e-9)
    }
}
