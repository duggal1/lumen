import Foundation
import LumenCore
import LumenProject
@testable import LumenDirector

/// Synthetic zoom-judgment corpus (A03). Every scenario is deterministic
/// event-stream data with human-labelled ground truth in SOURCE seconds.
/// This is NOT real footage: no accuracy claim from this corpus may be
/// presented as a real-recording gate (plan §1.4, §5.3).
struct ZoomGTRegion {
    var actionStart: Double
    var actionEnd: Double
    /// Normalized source focus (0...1, 0...1).
    var focusX: Double
    var focusY: Double
    var label: String
}

struct ZoomCorpusScenario {
    var name: String
    var duration: Double
    var events: [InputEvent] = []
    var ax: [AXFrame] = []
    var typing: [TypingTrace] = []
    var markers: [DirectorMarker] = []
    var activityGrids: [ActivityGrid] = []
    var cuts: [CutRange] = []
    var groundTruth: [ZoomGTRegion] = []
    /// Spans where the user is reading/hovering: any predicted zoom time
    /// overlapping these spans counts toward false-zoom-during-hover.
    var readingSpans: [ClosedRange<Double>] = []
    /// Held-out split (supervisor gate law): scenarios marked held-out are
    /// reported separately and must not be tuned against. Dev scenarios are
    /// the tuning set. Neither split is real footage.
    var heldOut: Bool = false

    var source: SourceInfo {
        SourceInfo(width: 1920, height: 1080, fps: 60, duration: duration,
                   backingScale: 1, originX: 0, originY: 0)
    }

    func timeline() -> Timeline {
        var tl = Timeline(duration: duration)
        tl.audio.speedRampsAuto = false
        if !cuts.isEmpty {
            tl.timeMap = TimeMap(sourceDuration: duration, trimStart: 0, trimEnd: duration, cuts: cuts)
        }
        return tl
    }

    func derive() -> Timeline {
        Director.derive(timeline(), input: DirectorInput(
            events: events, source: source, ax: ax,
            activityGrids: activityGrids, typing: typing, markers: markers), revision: 1)
    }
}

private func down(_ t: Double, _ x: Double, _ y: Double) -> InputEvent {
    InputEvent(t: t, kind: .down, x: Float(x), y: Float(y))
}
private func up(_ t: Double, _ x: Double, _ y: Double) -> InputEvent {
    InputEvent(t: t, kind: .up, x: Float(x), y: Float(y))
}
private func move(_ t: Double, _ x: Double, _ y: Double) -> InputEvent {
    InputEvent(t: t, kind: .move, x: Float(x), y: Float(y))
}
private func gt(_ s: Double, _ e: Double, _ x: Double, _ y: Double, _ label: String) -> ZoomGTRegion {
    ZoomGTRegion(actionStart: s, actionEnd: e, focusX: x / 1920, focusY: y / 1080, label: label)
}

enum ZoomCorpus {
    static var scenarios: [ZoomCorpusScenario] { all }

    /// Held-out split names. Tuning against these scenarios is forbidden;
    /// they exist only for the gate report (still synthetic — see header).
    static let heldOutNames: Set<String> = [
        "spacedDistantClicks", "clickThenRead", "duplicateSubframeClicks",
        "movesOnly", "rapidDistantPair", "typingTraceNoAX",
    ]

    static var all: [ZoomCorpusScenario] {
        base.map { scenario in
            var s = scenario
            s.heldOut = heldOutNames.contains(s.name)
            return s
        }
    }

    private static let base: [ZoomCorpusScenario] = [
        // 1. One click cluster (3 presses in ~0.9 s, same area) then idle.
        ZoomCorpusScenario(
            name: "singleClickCluster", duration: 14,
            events: [down(5.0, 700, 420), up(5.08, 700, 420),
                     down(5.4, 712, 428), up(5.48, 712, 428),
                     down(5.9, 690, 415), up(5.98, 690, 415)],
            groundTruth: [gt(5.0, 5.9, 700, 420, "click-cluster")],
            readingSpans: [8...14]),

        // 2. Three spaced distant clicks.
        ZoomCorpusScenario(
            name: "spacedDistantClicks", duration: 30,
            events: [down(4, 300, 300), up(4.08, 300, 300),
                     down(15, 1600, 800), up(15.08, 1600, 800),
                     down(25, 900, 200), up(25.08, 900, 200)],
            groundTruth: [gt(4, 4, 300, 300, "click-A"), gt(15, 15, 1600, 800, "click-B"),
                          gt(25, 25, 900, 200, "click-C")]),

        // 3. Long press-drag-release: zoom should stay through the hold.
        ZoomCorpusScenario(
            name: "longDragHold", duration: 16,
            events: [down(3, 400, 300)] +
                (0...22).map { move(3.25 + Double($0) * 0.25, 400 + Double($0) * 20, 300 + Double($0) * 4) } +
                [up(9.0, 840, 388)],
            groundTruth: [gt(3, 9, 400, 300, "drag-hold")]),

        // 4. Typing burst into a resolved AX field.
        ZoomCorpusScenario(
            name: "typingWithField", duration: 12,
            events: (0..<20).map {
                InputEvent(t: 4 + Double($0) * 0.1, kind: .keyDown, keyCode: 7, axFrameIndex: 1)
            },
            ax: [AXFrame(x: 760, y: 460, w: 400, h: 90)],
            groundTruth: [gt(4, 5.9, 960, 505, "typing-field")]),

        // 5. Hover/read only: slow pointer drift, no clicks, no keys.
        ZoomCorpusScenario(
            name: "hoverReadOnly", duration: 16,
            events: (0..<150).map { i in
                let t = Double(i) * 0.1
                return move(t, 960 + 120 * sin(t * 0.35), 540 + 60 * cos(t * 0.22))
            },
            groundTruth: [],
            readingSpans: [0...16]),

        // 6. One click, then a long reading stretch with hover only.
        ZoomCorpusScenario(
            name: "clickThenRead", duration: 18,
            events: [down(3, 600, 400), up(3.08, 600, 400)] +
                (0..<110).map { i in
                    let t = 5.5 + Double(i) * 0.1
                    return move(t, 1200 + 80 * sin(t * 0.3), 700 + 40 * cos(t * 0.25))
                },
            groundTruth: [gt(3, 3, 600, 400, "click")],
            readingSpans: [5.5...18]),

        // 7. Mixed: click, typing in a second field, explicit marker beat.
        ZoomCorpusScenario(
            name: "mixedClickTypingMarker", duration: 24,
            events: [down(4, 500, 350), up(4.08, 500, 350)] +
                (0..<16).map {
                    InputEvent(t: 10 + Double($0) * 0.1, kind: .keyDown, keyCode: 7, axFrameIndex: 1)
                },
            ax: [AXFrame(x: 200, y: 700, w: 500, h: 80)],
            markers: [DirectorMarker(start: 18, end: 19,
                                     rect: CGRect(x: 1400.0 / 1920, y: 300.0 / 1080,
                                                  width: 160.0 / 1920, height: 90.0 / 1080),
                                     label: "live-zoom")],
            groundTruth: [gt(4, 4, 500, 350, "click"), gt(10, 11.5, 450, 740, "typing"),
                          gt(18, 19, 1480, 345, "marker")]),

        // 8. Hostile duplicates: identical timestamps, sub-frame spacing.
        ZoomCorpusScenario(
            name: "duplicateSubframeClicks", duration: 10,
            events: [down(5, 700, 400), down(5, 700, 400), down(5, 700, 400),
                     down(5.016, 700, 400), down(5.033, 700, 400), up(5.08, 700, 400)],
            groundTruth: [gt(5, 5.033, 700, 400, "dup-cluster")]),

        // 9. Empty stream.
        ZoomCorpusScenario(name: "emptyStream", duration: 8, groundTruth: []),

        // 10. Moves only (no explicit interaction at all).
        ZoomCorpusScenario(
            name: "movesOnly", duration: 10,
            events: [move(0, 400, 300), move(3, 900, 500), move(6, 1400, 700), move(10, 900, 500)],
            groundTruth: [],
            readingSpans: [0...10]),

        // 11. A click inside a removed cut must not snap onto kept footage.
        ZoomCorpusScenario(
            name: "cutSkipsClick", duration: 14,
            events: [down(5, 600, 400), up(5.08, 600, 400),
                     down(7.5, 1200, 700), up(7.58, 1200, 700),
                     down(11, 600, 400), up(11.08, 600, 400)],
            cuts: [CutRange(start: 6, end: 9)],
            groundTruth: [gt(5, 5, 600, 400, "kept-1"), gt(11, 11, 600, 400, "kept-2")]),

        // 12. Rapid distant pair: Lumen judgment re-aims (spatial split),
        // Recordly's spatial-blind cluster would merge the first two.
        ZoomCorpusScenario(
            name: "rapidDistantPair", duration: 18,
            events: [down(5, 300, 400), up(5.08, 300, 400),
                     down(6.2, 1650, 700), up(6.28, 1650, 700),
                     down(14, 1650, 700), up(14.08, 1650, 700)],
            groundTruth: [gt(5, 5, 300, 400, "left"), gt(6.2, 6.2, 1650, 700, "right-1"),
                          gt(14, 14, 1650, 700, "right-2")]),

        // 13. Hostile stream: unsorted, NaN/negative times, off-screen
        // points, varied key codes (incl. unicode-adjacent virtual codes).
        // One valid click must survive; nothing may be non-finite/out-of-trim.
        ZoomCorpusScenario(
            name: "hostileStream", duration: 10,
            events: [down(5, 800, 450), up(5.08, 800, 450),
                     move(.nan, 100, 100), move(-3, 100, 100), move(2, -5000, 99999),
                     InputEvent(t: 3.0, kind: .keyDown, keyCode: 49),
                     InputEvent(t: 3.12, kind: .keyDown, keyCode: 50),
                     InputEvent(t: 3.24, kind: .keyDown, keyCode: 0),
                     InputEvent(t: 3.36, kind: .keyDown, keyCode: 6),
                     down(5, 800, 450)],
            groundTruth: [gt(5, 5, 800, 450, "valid-click")]),

        // 14. Typing burst with only a pixel TypingTrace (no AX field).
        ZoomCorpusScenario(
            name: "typingTraceNoAX", duration: 12,
            events: (0..<16).map { InputEvent(t: 3 + Double($0) * 0.25, kind: .keyDown, keyCode: 7) },
            typing: [TypingTrace(t0: 3, t1: 6.75,
                                 rect: CGRect(x: 280, y: 520, width: 1400, height: 36),
                                 samples: (0..<16).map {
                                     TypingTrace.Sample(t: 3 + Double($0) * 0.25,
                                                        x: 300 + Double($0) * 55, y: 538)
                                 })],
            groundTruth: [gt(3, 6.75, 700, 538, "typing-trace")]),

        // 15. Hover-associated visual change only: sidebar highlight cells
        // change beside a stationary cursor; no click seeds a result.
        ZoomCorpusScenario(
            name: "hoverVisualChange", duration: 16,
            events: [InputEvent(t: 0.5, kind: .down, x: 80, y: 100)] +
                (0..<140).map { InputEvent(t: 0.8 + Double($0) * 0.1, kind: .move, x: 80, y: 100) },
            activityGrids: (0...150).map { i in
                var cells = [UInt8](repeating: 0, count: ActivityConst.cells)
                if (20...120).contains(i) {
                    for y in 2...3 { for x in 1...3 { cells[y * ActivityConst.gw + x] = 255 } }
                }
                return ActivityGrid(t: Double(i) / 10, cells: cells)
            },
            groundTruth: [gt(0.5, 0.5, 80, 100, "seed-click")],
            readingSpans: [2...16]),
    ]
}
