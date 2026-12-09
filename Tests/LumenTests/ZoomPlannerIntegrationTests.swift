import Foundation
import Testing
import LumenCore
import LumenProject
@testable import LumenDirector

/// Integration acceptance for the A03 zoom-judgment slice.
///
/// Supervisor numeric gates (approved): precision >= 0.90, recall >= 0.85
/// on HELD-OUT corpus, zero sustained (>2 s) false zooms during reading.
/// Measured here on the SYNTHETIC corpus held-out split only:
/// UNVERIFIED-ON-REAL-FOOTAGE. These floors are regression floors for the
/// synthetic corpus; the real held-out gate needs labelled real recordings
/// (plan §5.3), which do not exist in this repo yet.
@Suite(.serialized) struct ZoomPlannerIntegrationTests {
    private var source16: SourceInfo {
        SourceInfo(width: 1920, height: 1080, fps: 60, duration: 16,
                   backingScale: 1, originX: 0, originY: 0)
    }

    @Test func heldOutSyntheticFloors() {
        let held = ZoomCorpusHarness.heldOutMetrics()
        let line = "ZOOM-HELDOUT-SYNTHETIC [UNVERIFIED-ON-REAL-FOOTAGE] " + held.summary
        FileHandle.standardError.write(Data((line + "\n").utf8))
        print(line)
        #expect(held.precision >= 0.90, "synthetic held-out precision below gate: \(held.summary)")
        #expect(held.recall >= 0.85, "synthetic held-out recall below gate: \(held.summary)")
        #expect(held.maxSustainedFalseZoom <= 2.0,
                "sustained false zoom >2s in reading: \(held.summary)")
    }

    @Test func hoverAloneNeverZoomsEndToEnd() {
        // Moves + hover-associated visual change, no corroborating action
        // beyond a seed click at 0.5 s: exactly the seed-click shot may
        // exist; nothing may live inside the reading span.
        let scenario = ZoomCorpus.scenarios.first { $0.name == "hoverVisualChange" }!
        let tl = scenario.derive()
        let m = ZoomCorpusHarness.measure(scenario: scenario, segments: tl.zoom)
        #expect(m.maxSustainedFalseZoom <= 2.0, "hover visual change sustained a zoom: \(m.summary)")
        #expect(tl.zoom.count == 1, "expected seed click only, got \(tl.zoom.count)")
    }

    @Test func visualActivityShotsReachThePlanner() {
        // Corroborated sustained visual response to a click: builder shot
        // must survive into Director output (previously discarded).
        let events = [InputEvent(t: 0.5, kind: .down, x: 80, y: 100)] +
            (0..<140).map { InputEvent(t: 0.8 + Double($0) * 0.1, kind: .move, x: 80, y: 100) }
        let grids = (0...160).map { i -> ActivityGrid in
            var cells = [UInt8](repeating: 0, count: ActivityConst.cells)
            if i >= 12 && i <= 125 && !(55...65).contains(i) {
                let bottom = min(16, 9 + (i - 12) / 5)
                for y in 8...bottom { for x in 27...32 { cells[y * ActivityConst.gw + x] = 255 } }
                for y in 2...3 { for x in 1...3 { cells[y * ActivityConst.gw + x] = 255 } }
            }
            return ActivityGrid(t: Double(i) / 10, cells: cells)
        }
        var tl = Timeline(duration: 16)
        tl.audio.speedRampsAuto = false
        let out = Director.derive(tl, input: DirectorInput(
            events: events, source: source16, activityGrids: grids), revision: 1)
        #expect(out.zoom.contains { $0.end > 12 },
                "sustained visual shot did not reach planner output: \(out.zoom.map { "\($0.start)-\($0.end)" })")
    }

    @Test func pressReleaseExtendsHold() throws {
        let events = [InputEvent(t: 3, kind: .down, x: 700, y: 420),
                      InputEvent(t: 5.5, kind: .up, x: 700, y: 420)]
        var tl = Timeline(duration: 10)
        tl.audio.speedRampsAuto = false
        let out = Director.derive(tl, input: DirectorInput(
            events: events, source: SourceInfo(width: 1920, height: 1080, fps: 60, duration: 10,
                                               backingScale: 1, originX: 0, originY: 0)), revision: 1)
        let seg = try #require(out.zoom.first, "expected one segment, got \(out.zoom.count)")
        #expect(out.zoom.count == 1)
        #expect(seg.end >= 5.49, "hold ended before release: \(seg)")
    }

    @Test func clusterGapMeasuredFromRelease() {
        func derive(_ times: [(Double, Double)]) -> Timeline {
            var events: [InputEvent] = []
            for (d, u) in times {
                events.append(InputEvent(t: d, kind: .down, x: 700, y: 420))
                events.append(InputEvent(t: u, kind: .up, x: 700, y: 420))
            }
            var tl = Timeline(duration: 12)
            tl.audio.speedRampsAuto = false
            return Director.derive(tl, input: DirectorInput(
                events: events, source: SourceInfo(width: 1920, height: 1080, fps: 60, duration: 12,
                                                   backingScale: 1, originX: 0, originY: 0)), revision: 1)
        }
        // Gap from release 2.1 -> 4.4 is 2.3 s (<= 2.5): one cluster, one shot.
        #expect(derive([(2, 2.1), (4.4, 4.5)]).zoom.count == 1)
        // Gap from release 2.1 -> 5.0 is 2.9 s (> 2.5): two shots.
        #expect(derive([(2, 2.1), (5.0, 5.1)]).zoom.count == 2)
    }

    @Test func manualZoomIsNeverOverriddenByAuto() {
        let manual = ZoomSegment(start: 4, end: 6, scale: 2, focus: .fixed(x: 0.5, y: 0.5), origin: .manual)
        var tl = Timeline(duration: 12)
        tl.audio.speedRampsAuto = false
        tl.zoom = [manual]
        let out = Director.derive(tl, input: DirectorInput(
            events: [InputEvent(t: 5, kind: .down, x: 900, y: 500)],
            source: SourceInfo(width: 1920, height: 1080, fps: 60, duration: 12,
                               backingScale: 1, originX: 0, originY: 0)), revision: 1)
        #expect(out.zoom == [manual], "auto direction fought a manual zoom: \(out.zoom)")
    }

    @Test func suppressedAutoZoomStaysDeleted() throws {
        let input = DirectorInput(
            events: [InputEvent(t: 5, kind: .down, x: 900, y: 500)],
            source: SourceInfo(width: 1920, height: 1080, fps: 60, duration: 12,
                               backingScale: 1, originX: 0, originY: 0))
        var tl = Timeline(duration: 12)
        tl.audio.speedRampsAuto = false
        let first = Director.derive(tl, input: input, revision: 1)
        let auto = try #require(first.zoom.first, "expected an auto zoom to suppress")
        var second = first
        second.zoom.removeAll { $0.id == auto.id }
        second.suppressedAuto = [auto.id.uuidString]
        let out = Director.derive(second, input: input, revision: 1)
        #expect(!out.zoom.contains { $0.id == auto.id }, "deleted auto zoom resurrected")
    }

    @Test func liveZoomMarkerIsGroundTruth() throws {
        let marker = try #require(Director.liveZoomMarker(
            start: 10, end: 10.2, cursorX: 1500, cursorY: 400, source: source16))
        #expect(marker.label == Director.liveZoomMarkerLabel)
        var tl = Timeline(duration: 16)
        tl.audio.speedRampsAuto = false
        let events = [InputEvent(t: 10.5, kind: .down, x: 300, y: 800)]
        let out = Director.derive(tl, input: DirectorInput(
            events: events, source: source16, markers: [marker]), revision: 1)
        // Marker shot exists at its own subject even though a distant
        // click follows 0.5 s later; the click re-aims, neither erases
        // the other (§5.4: explicit markers are ground truth).
        #expect(out.zoom.contains { abs($0.start - 10) < 0.01 },
                "live marker shot missing: \(out.zoom.map { "\($0.start)-\($0.end)" })")
        #expect(out.zoom.count == 2, "expected marker + click shots, got \(out.zoom.count)")
        // Invalid live-marker geometry invents nothing.
        #expect(Director.liveZoomMarker(start: 1, end: 1, cursorX: .nan, cursorY: 0, source: source16) == nil)
        #expect(Director.liveZoomMarker(start: 1, end: 1, cursorX: 99999, cursorY: 0, source: source16) == nil)
    }

    @Test func suggestionLayerLeadInIsOneSecondOnCorpusClicks() {
        // Engine layer (edited timeline == source here, no cuts/ramps):
        // singleClickCluster's first press at 5.0 must yield a block
        // starting at 4.0 (1 s lead-in), unlike the segment layer whose
        // start is the event itself by Lumen convention.
        let scenario = ZoomCorpus.scenarios.first { $0.name == "singleClickCluster" }!
        var clicks: [ZoomSuggestionClick] = []
        var pending: InputEvent?
        for e in scenario.events.sorted(by: { $0.t < $1.t }) {
            if e.kind == .down { pending = e }
            if e.kind == .up, let d = pending {
                clicks.append(ZoomSuggestionClick(center: d.t, release: e.t,
                                                  focusX: Double(d.x) / 1920, focusY: Double(d.y) / 1080))
                pending = nil
            }
        }
        let r = ZoomSuggestionEngine.suggest(clicks: clicks, totalTimeline: scenario.duration,
                                             entry: 0.45, hold: 0.9, exit: 0.7)
        #expect(r.status == .ok && r.suggestions.count == 1)
        #expect(abs(r.suggestions[0].start - 4.0) < 0.002, "got \(r.suggestions[0].start)")
    }
}
