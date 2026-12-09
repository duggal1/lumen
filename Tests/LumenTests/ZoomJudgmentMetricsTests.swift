import Foundation
import Testing
import LumenCore
import LumenProject
@testable import LumenDirector

/// Metrics harness for the synthetic zoom-judgment corpus (A03, plan §5.3).
///
/// Matching rule: a predicted region matches a ground-truth region when it
/// overlaps `[actionStart - 1.05, actionEnd]` (1 s maximum block lead-in plus
/// epsilon) and, where the prediction carries a fixed/element focus, the
/// focus is within 0.20 normalized units of the labelled focus. `.follow`
/// segments carry no single focus and match on overlap alone. Each
/// prediction matches at most one ground-truth region (greedy, GT order).
///
/// Lead-in is reported on two layers honestly:
/// - segment layer (Director.derive ZoomSegments): `actionStart - start`.
///   Lumen convention is segment.start == event time (the camera solver
///   owns the rendered ramp via CameraParams.leadIn), so the ideal is 0.
/// - suggestion layer (ZoomSuggestionEngine, added with the port): ideal
///   block lead-in is 1.0 s (Recordly AUTO_ZOOM_LEAD_IN), reported by the
///   engine acceptance tests, not here.
///
/// SYNTHETIC CORPUS ONLY. Numbers from this harness are a baseline for
/// relative regression, never a real-footage accuracy gate (§1.4).
struct ZoomCorpusMetrics {
    var matchedPredictions = 0
    var totalPredictions = 0
    var matchedGroundTruth = 0
    var totalGroundTruth = 0
    var readingSeconds = 0.0
    var falseZoomSecondsInReading = 0.0
    var maxSustainedFalseZoom = 0.0
    /// Segment-layer arrival lead error: |actionStart - segment.start|.
    var leadErrors: [Double] = []

    var precision: Double { totalPredictions == 0 ? 1 : Double(matchedPredictions) / Double(totalPredictions) }
    var recall: Double { totalGroundTruth == 0 ? 1 : Double(matchedGroundTruth) / Double(totalGroundTruth) }
    var falseZoomRateInReading: Double { readingSeconds <= 0 ? 0 : falseZoomSecondsInReading / readingSeconds }
    var meanLeadError: Double { leadErrors.isEmpty ? 0 : leadErrors.reduce(0, +) / Double(leadErrors.count) }

    mutating func absorb(_ other: ZoomCorpusMetrics) {
        matchedPredictions += other.matchedPredictions
        totalPredictions += other.totalPredictions
        matchedGroundTruth += other.matchedGroundTruth
        totalGroundTruth += other.totalGroundTruth
        readingSeconds += other.readingSeconds
        falseZoomSecondsInReading += other.falseZoomSecondsInReading
        maxSustainedFalseZoom = max(maxSustainedFalseZoom, other.maxSustainedFalseZoom)
        leadErrors += other.leadErrors
    }

    var summary: String {
        String(format: "P=%.3f R=%.3f falseInReading=%.4f maxSustained=%.2fs meanSegLeadErr=%.3fs pred=%d/%d gt=%d/%d",
               precision, recall, falseZoomRateInReading, maxSustainedFalseZoom, meanLeadError,
               matchedPredictions, totalPredictions, matchedGroundTruth, totalGroundTruth)
    }
}

enum ZoomCorpusHarness {
    static func focus(of segment: ZoomSegment) -> (x: Double, y: Double)? {
        switch segment.focus {
        case .fixed(let x, let y): return (x, y)
        case .element(let x, let y, let w, let h): return (x + w / 2, y + h / 2)
        case .follow: return nil
        }
    }

    static func measure(scenario: ZoomCorpusScenario, segments: [ZoomSegment]) -> ZoomCorpusMetrics {
        var m = ZoomCorpusMetrics()
        m.totalPredictions = segments.count
        m.totalGroundTruth = scenario.groundTruth.count
        var usedPred = Set<Int>()
        for g in scenario.groundTruth {
            for (i, s) in segments.enumerated() where !usedPred.contains(i) {
                guard s.start < g.actionEnd + 0.05, s.end > g.actionStart - 1.05 else { continue }
                if let f = focus(of: s) {
                    guard hypot(f.x - g.focusX, f.y - g.focusY) <= 0.20 else { continue }
                }
                usedPred.insert(i)
                m.matchedPredictions += 1
                m.matchedGroundTruth += 1
                m.leadErrors.append(abs(g.actionStart - s.start))
                break
            }
        }
        for span in scenario.readingSpans {
            m.readingSeconds += span.upperBound - span.lowerBound
            for s in segments {
                let lo = max(s.start, span.lowerBound), hi = min(s.end, span.upperBound)
                if hi > lo {
                    m.falseZoomSecondsInReading += hi - lo
                    m.maxSustainedFalseZoom = max(m.maxSustainedFalseZoom, hi - lo)
                }
            }
        }
        return m
    }

    static func table(layer: String, heldOutOnly: Bool = false) -> (String, ZoomCorpusMetrics) {
        var all = ZoomCorpusMetrics()
        var dev = ZoomCorpusMetrics()
        var held = ZoomCorpusMetrics()
        var lines = ["ZOOM-CORPUS [\(layer)] synthetic-only — not real-footage evidence"]
        for scenario in ZoomCorpus.scenarios where !heldOutOnly || scenario.heldOut {
            FileHandle.standardError.write(Data("ZOOM-CORPUS-DERIVE \(scenario.name)\n".utf8))
            let tl = scenario.derive()
            FileHandle.standardError.write(Data("ZOOM-CORPUS-DERIVED \(scenario.name) segs=\(tl.zoom.count)\n".utf8))
            let m = measure(scenario: scenario, segments: tl.zoom)
            FileHandle.standardError.write(Data("ZOOM-CORPUS-MEASURED \(scenario.name)\n".utf8))
            all.absorb(m)
            if scenario.heldOut { held.absorb(m) } else { dev.absorb(m) }
            lines.append(String(format: "  %@%@ segs=%d %@ gt=%@", scenario.name.padding(toLength: 22, withPad: " ", startingAt: 0),
                                scenario.heldOut ? "[held-out]" : "[dev]     ", tl.zoom.count, m.summary,
                                scenario.groundTruth.map(\.label).joined(separator: ",")))
        }
        lines.append("  DEV      " + dev.summary)
        lines.append("  HELD-OUT " + held.summary)
        lines.append("  CORPUS TOTAL " + all.summary)
        return (lines.joined(separator: "\n"), all)
    }

    static func heldOutMetrics() -> ZoomCorpusMetrics {
        var held = ZoomCorpusMetrics()
        for scenario in ZoomCorpus.scenarios where scenario.heldOut {
            held.absorb(measure(scenario: scenario, segments: scenario.derive().zoom))
        }
        return held
    }
}

@Suite(.serialized) struct ZoomJudgmentMetricsTests {
    /// Baseline measurement harness (A03 phase 1). Asserts only invariants
    /// that must hold at any quality level; the printed table is the baseline
    /// evidence recorded in the PR. Numeric acceptance floors live in
    /// ZoomSuggestionEngineTests / ZoomPlannerIntegrationTests and are
    /// labelled synthetic-only there.
    @Test func corpusInvariantsHoldForEveryScenario() {
        let (table, all) = ZoomCorpusHarness.table(layer: "director-segments-baseline")
        FileHandle.standardError.write(Data((table + "\n").utf8))
        print(table)
        for scenario in ZoomCorpus.scenarios {
            let tl = scenario.derive()
            for s in tl.zoom {
                #expect(s.start.isFinite && s.end.isFinite && s.scale.isFinite,
                        "\(scenario.name): non-finite segment \(s)")
                #expect(s.end > s.start, "\(scenario.name): inverted segment \(s)")
                #expect(s.start >= 0 && s.end <= scenario.duration + 1e-9,
                        "\(scenario.name): segment outside trim \(s)")
                #expect(s.scale > 1.001 && s.scale <= 2.0 + 1e-9,
                        "\(scenario.name): scale outside configured cap \(s.scale)")
            }
        }
        // Non-vacuous: the corpus must find real behaviour, not all-empty.
        #expect(all.totalGroundTruth >= 12, "corpus GT shrank: \(all.summary)")
        #expect(all.totalPredictions > 0, "planner produced nothing on the corpus")
        #expect(all.recall > 0, "planner matched nothing on the corpus")
    }

    @Test func hoverOnlyScenariosProduceNoZoom() {
        for name in ["hoverReadOnly", "movesOnly"] {
            let scenario = ZoomCorpus.scenarios.first { $0.name == name }!
            let tl = scenario.derive()
            #expect(tl.zoom.isEmpty, "\(name) produced \(tl.zoom.count) zooms from hover alone")
        }
    }
}
