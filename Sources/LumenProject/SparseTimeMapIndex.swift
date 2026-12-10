import Foundation
import LumenCore

/// Production sparse replacement for `TimeMap`'s dense 240 Hz lookup lattice
/// (`Models.swift` `TimeMap.rebuild()`), implementing plan §12.2's streaming
/// law: storage and rebuild cost depend on edit complexity, not duration.
///
/// # Why the dense table is the problem
/// `TimeMap` materialises one `Double` per 1/240 s tick over the whole trim
/// and rebuilds it O(ticks) on *every* mutation (`didSet` on five stored
/// properties). A 60-minute take costs 864,001 ticks = 6.9 MB held for the
/// life of every timeline copy, and every cut/ramp keystroke pays a
/// whole-program rebuild. The map's integral is piecewise simple, though:
/// inside a cut the output value is constant, inside a ramp's interior it is
/// linear at `ds/speed`, and only inside a ramp's two smoothstep fades
/// (≤ 0.5 s each side, `TimeMap`'s own fade law) does it need per-tick knots.
///
/// # Representation
/// The same 240 Hz midpoint lattice as the dense table (`ds = 1/240`,
/// tick `i` sampled at `trimStart + (i + 0.5) * ds`), compressed into spans
/// between edit boundaries (cut starts/ends, ramp starts/ends and their fade
/// edges, snapped to the lattice with the dense midpoint predicate). A span
/// is one of: constant (cut, step 0), linear (step `ds` or `ds/speed`), or
/// knotted (fade region; retains the exact per-tick cumulative values the
/// dense rebuild would accumulate there).
///
/// # Complexity (S = spans ≤ 1 + 2·cuts + 4·ramps, F = retained fade ticks
/// ≤ 242 per ramp, n = trim ticks)
/// - Build: O(S log S + F) time, O(S + F) memory. No O(n) pass anywhere.
/// - `output(atSource:)`: O(log S).
/// - `source(atOutput:)`: O(log n · log S) — a binary search over virtual
///   ticks that deliberately mirrors `TimeMap.source(atOutput:)`'s dense
///   search (same epsilon seam rule), so cut-plateau seam selection matches
///   the dense table by construction rather than by a second, divergent
///   span-selection heuristic.
/// - `speed(atOutput:)`: two `source(atOutput:)` calls, same as dense.
///
/// # Equivalence contract
/// Lookups agree with the dense table up to float-accumulation regrouping:
/// the dense rebuild adds `ds/m` tick-by-tick sequentially, a linear span
/// here computes `length * step` in one multiplication. The worst-case
/// divergence is bounded by roughly `n · outputDuration · 2^-52` seconds
/// (≈ 9e-5 s at the 24 h ceiling, ~1e-9 s for hour-long takes) — far below
/// one 240 Hz tick (4.17 ms) and one 60 fps frame. Knotted fade spans retain
/// the dense table's own per-tick accumulation, so fade regions match to
/// the last addition within the span.
///
/// # ORCHESTRATOR PATCH REQUEST — `Sources/LumenProject/Models.swift`, `TimeMap`
/// (A11 does not edit `Models.swift`; apply verbatim at the integration step.
/// Persisted CodingKeys, `==`, and `rebuildCount` semantics are unchanged —
/// the sparse index is rebuilt-on-mutation derived state, exactly like `out`.)
/// 1. Replace `private var out: [Double] = []` (line ~641) with:
///        private var sparse: SparseTimeMapIndex?
/// 2. Replace the body of `rebuild()` (lines ~664–689) with:
///        private mutating func rebuild() {
///            rebuildCount += 1
///            sparse = SparseTimeMapIndex(self)
///        }
///    `SparseTimeMapIndex.init(_:)` re-derives the finite/24 h guards itself
///    and yields an empty index (ticks 0, outputDuration 0) for exactly the
///    inputs where the dense rebuild produced `out = [0]`.
/// 3. Replace `public var outputDuration: Double { out.last ?? 0 }` with:
///        public var outputDuration: Double { sparse?.outputDuration ?? 0 }
/// 4. Replace the bodies of `output(atSource:)` and `source(atOutput:)`
///    (lines ~692–717) with delegation:
///        public func output(atSource s: Double) -> Double {
///            sparse?.output(atSource: s) ?? 0
///        }
///        public func source(atOutput t: Double) -> Double {
///            sparse?.source(atOutput: t) ?? (trimStart.isFinite ? trimStart : 0)
///        }
///    (`sparse == nil` only before the first `rebuild()`; every init path
///    already calls `rebuild()`, and the fallbacks reproduce the dense
///    empty-table results.)
/// 5. `speed(atOutput:)` needs no change — it already derives from
///    `source(atOutput:)`; `isCut(_:)` reads stored cuts directly.
/// 6. `private static let ds` in `TimeMap` becomes unused after step 4 if
///    nothing else references it — delete it in the same patch (grep first;
///    `SparseTimeMapIndex` owns the lattice constant now).
/// Every `didSet` still calls `rebuild()` exactly once per mutation, so
/// `rebuildCount` instrumentation and bulk-edit guarantees are preserved.
public struct SparseTimeMapIndex: Sendable {
    /// The integration lattice, identical to `TimeMap`'s dense `ds`.
    static let ds = 1.0 / 240
    /// Inclusive upper bound on trim seconds, identical to the dense guard.
    static let maxTrimSeconds = 24.0 * 3600

    private struct Span: Sendable {
        let first: Int, end: Int                    // tick range [first, end)
        let outputStart: Double, outputEnd: Double
        let step: Double                            // output seconds per tick; 0 in a cut
        let knots: [Double]?                        // fade spans only: cumulative output per tick, knots[0] == 0

        func value(at tick: Int) -> Double {
            if let knots { return outputStart + knots[tick - first] }
            return outputStart + Double(tick - first) * step
        }
    }

    private let trimStart: Double
    private let ticks: Int
    private let spans: [Span]
    private let knotArrayCount: Int

    /// Output seconds after the last tick; 0 for an empty/invalid map,
    /// matching the dense table's `out.last ?? 0`.
    public var outputDuration: Double { spans.last?.outputEnd ?? 0 }
    /// Number of compressed spans (storage driver #1).
    public var segmentCount: Int { spans.count }
    /// Retained per-tick fade values (storage driver #2); ≤ ~242 per ramp.
    public var retainedKnots: Int { spans.reduce(0) { $0 + ($1.knots?.count ?? 0) } }
    /// Ticks the dense table would have materialised (`ticks + 1` entries).
    public var denseTickCount: Int { ticks + 1 }

    /// Honest payload estimate (not RSS): span records at 64 B each
    /// (5 × 8-byte fields + optional-array reference, rounded), 16 B
    /// overhead per retained knot array, 8 B per knot, 16 B span-array
    /// header. Compare against the dense table's `(ticks + 1) * 8` bytes.
    public var estimatedStorageBytes: Int {
        16 + spans.count * 64 + knotArrayCount * 16 + retainedKnots * 8
    }

    /// Builds the sparse index for `map` with the exact filter, sort, fade,
    /// and midpoint-lattice semantics of `TimeMap.rebuild()`. Invalid trims
    /// (non-finite, negative span, or over the 24 h ceiling) yield the empty
    /// index the dense rebuild's `out = [0]` represented.
    public init(_ map: TimeMap) {
        let start = map.trimStart, end = map.trimEnd
        trimStart = start
        let count = ((end - start) / Self.ds).rounded(.up)
        guard start.isFinite, end.isFinite, count.isFinite, count >= 0,
              count <= Self.maxTrimSeconds / Self.ds else {
            ticks = 0; spans = []; knotArrayCount = 0; return
        }
        let n = Int(count)
        ticks = n
        guard n > 0 else { spans = []; knotArrayCount = 0; return }

        let ramps = map.ramps.filter {
            $0.start.isFinite && $0.end.isFinite && $0.end > $0.start &&
                $0.speed.isFinite && $0.speed > 0
        }.sorted { $0.start < $1.start }
        let cuts = map.cuts.filter {
            $0.start.isFinite && $0.end.isFinite && $0.end > $0.start
        }.sorted { $0.start < $1.start }

        func midpoint(_ i: Int) -> Double { start + (Double(i) + 0.5) * Self.ds }
        // Boundary = first tick whose midpoint reaches `time` (strict variant
        // for ramp ends/fade trailing edges), mirroring the dense rebuild's
        // per-tick midpoint predicate rather than rounding a converted
        // coordinate, so exact cut boundaries keep dense semantics.
        func boundary(_ time: Double, strict: Bool = false) -> Int {
            Self.lowerBound(n) { strict ? midpoint($0) > time : midpoint($0) >= time }
        }
        func fade(_ ramp: SpeedRamp) -> Double {
            max(min(0.5, (ramp.end - ramp.start) / 4), 0.01)
        }
        var boundaries: Set<Int> = [0, n]
        for cut in cuts {
            boundaries.insert(boundary(cut.start))
            boundaries.insert(boundary(cut.end))
        }
        for ramp in ramps {
            let w = fade(ramp)
            boundaries.insert(boundary(ramp.start))
            boundaries.insert(boundary(ramp.end, strict: true))
            boundaries.insert(boundary(ramp.start + w))
            boundaries.insert(boundary(ramp.end - w, strict: true))
        }
        let ordered = boundaries.sorted()
        var built: [Span] = []
        built.reserveCapacity(max(ordered.count - 1, 0))
        var total = 0.0, ri = 0, ci = 0, knotArrays = 0

        for (a, b) in zip(ordered, ordered.dropFirst()) {
            guard b > a else { continue }
            let first = midpoint(a), last = midpoint(b - 1)
            // First cut/ramp covering this span's first tick — the same
            // "earliest active entry wins" rule the dense per-tick scan
            // applies (cuts take precedence over ramps, as in dense).
            while ci < cuts.count && cuts[ci].end <= first { ci += 1 }
            while ri < ramps.count && ramps[ri].end < first { ri += 1 }
            let cut = ci < cuts.count && cuts[ci].start <= first
            let ramp = ri < ramps.count && ramps[ri].start <= first ? ramps[ri] : nil
            var step = Self.ds
            var knots: [Double]?
            if cut { step = 0 }
            else if let ramp, ramp.speed != 1 {
                let w = fade(ramp)
                if first >= ramp.start + w && last <= ramp.end - w {
                    step = Self.ds / ramp.speed
                } else {
                    // Fade region: retain the dense table's exact per-tick
                    // accumulation so this span matches tick-for-tick.
                    var values = [0.0]
                    values.reserveCapacity(b - a + 1)
                    var sum = 0.0
                    for i in a..<b {
                        let t = midpoint(i)
                        let rate = 1 + (ramp.speed - 1) *
                            smoothstep((t - ramp.start) / w) * smoothstep((ramp.end - t) / w)
                        sum += Self.ds / rate
                        values.append(sum)
                    }
                    knots = values
                    knotArrays += 1
                }
            }
            let next = total + (knots?.last ?? (Double(b - a) * step))
            built.append(Span(first: a, end: b, outputStart: total, outputEnd: next,
                              step: step, knots: knots))
            total = next
        }
        spans = built
        knotArrayCount = knotArrays
    }

    /// Output time for a source time, mirroring `TimeMap.output(atSource:)`:
    /// 0 at/before the trim start, `outputDuration` at/after the last tick,
    /// linear interpolation between lattice ticks in between.
    public func output(atSource s: Double) -> Double {
        guard s.isFinite, trimStart.isFinite else { return 0 }
        let f = (s - trimStart) / Self.ds
        guard f.isFinite, f > 0 else { return 0 }
        guard f < Double(ticks) else { return outputDuration }
        let i = Int(f)
        let index = Self.lowerBound(spans.count) { spans[$0].end > i }
        guard index < spans.count else { return outputDuration }
        let span = spans[index]
        let lo = span.value(at: i), hi = span.value(at: i + 1)
        return lo + (hi - lo) * (f - Double(i))
    }

    /// Source time for an output time, mirroring `TimeMap.source(atOutput:)`
    /// including its cut-plateau epsilon rule: the search selects the last
    /// tick whose output value is ≤ `t + eps`, so an exact seam time resolves
    /// to the first retained source time after the cut.
    public func source(atOutput t: Double) -> Double {
        guard t.isFinite, trimStart.isFinite, ticks > 0 else {
            return trimStart.isFinite ? trimStart : 0
        }
        if t < 0 { return trimStart }
        if t >= outputDuration { return trimStart + Double(ticks) * Self.ds }
        let eps = Self.ds * 1e-6
        var lo = 0, hi = ticks
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if tickOutput(mid) <= t + eps { lo = mid } else { hi = mid }
        }
        let cur = tickOutput(lo), spanOut = tickOutput(lo + 1) - cur
        // Clamp instead of extrapolating past the seam (dense does the same).
        let f = spanOut > 0 ? min(max((t - cur) / spanOut, 0), 1) : 0
        return trimStart + (Double(lo) + f) * Self.ds
    }

    /// Mirrors `TimeMap.speed(atOutput:)` — a finite-difference playback
    /// rate in source seconds per output second.
    public func speed(atOutput t: Double) -> Double {
        (source(atOutput: t + 0.01) - source(atOutput: t)) / 0.01
    }

    /// Virtual dense-table value at tick `i` without materialising the table.
    private func tickOutput(_ i: Int) -> Double {
        if i >= ticks { return outputDuration }
        let index = Self.lowerBound(spans.count) { spans[$0].end > i }
        guard index < spans.count else { return outputDuration }
        return spans[index].value(at: i)
    }

    private static func lowerBound(_ count: Int, where predicate: (Int) -> Bool) -> Int {
        var lo = 0, hi = count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if predicate(mid) { hi = mid } else { lo = mid + 1 }
        }
        return lo
    }
}
