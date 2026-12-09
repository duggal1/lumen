import Testing
import Foundation
@testable import LumenProject
import LumenAudio

/// A11 (Streaming perf/memory, plan §12.2): sparse TimeMap == dense TimeMap
/// equivalence, and chunked streaming audio windows == whole-buffer slices.
/// Deterministic (seeded SplitMix64) so failures reproduce exactly.
@Suite struct StreamingMemoryTests {
    private static let ds = 1.0 / 240

    // MARK: - Seeded PRNG + generators

    private struct SplitMix64: Sendable {
        var state: UInt64
        init(seed: UInt64) { state = seed }
        mutating func next() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
        mutating func double(_ lo: Double, _ hi: Double) -> Double {
            lo + (hi - lo) * (Double(next() >> 11) / Double(1 << 53))
        }
        mutating func int(_ lo: Int, _ hi: Int) -> Int {
            lo + Int(next() % UInt64(hi - lo + 1))
        }
    }

    private func randomMap(_ rng: inout SplitMix64) -> TimeMap {
        let dur = rng.double(5, 180)
        var trimStart = rng.double(0, dur * 0.2)
        var trimEnd = dur - rng.double(0, dur * 0.2)
        if trimEnd < trimStart { swap(&trimStart, &trimEnd) }
        var cuts: [CutRange] = []
        for _ in 0..<rng.int(0, 5) {
            let a = rng.double(trimStart - 5, trimEnd)
            cuts.append(CutRange(start: a, end: a + rng.double(0.001, 20)))
        }
        var ramps: [SpeedRamp] = []
        for _ in 0..<rng.int(0, 5) {
            let a = rng.double(trimStart - 5, trimEnd)
            // Includes sub-fade durations and exact-1.0 speeds on purpose.
            let speed = rng.double(0, 1) < 0.15 ? 1.0 : rng.double(0.2, 8)
            ramps.append(SpeedRamp(start: a, end: a + rng.double(0.005, 40), speed: speed))
        }
        return TimeMap(sourceDuration: dur, trimStart: trimStart, trimEnd: trimEnd,
                       ramps: ramps, cuts: cuts)
    }

    /// Accumulation-regrouping tolerance: dense adds per tick, sparse linear
    /// spans multiply. Worst-case linear bound n·magnitude·2^-52, floored;
    /// for the ≤180 s fuzz durations this is 1e-6 (observed ≪ that).
    private func outTol(_ dense: TimeMap) -> Double {
        let ticks = max(1.0, (dense.trimEnd - dense.trimStart) * 240)
        return max(1e-6, ticks * max(1.0, dense.outputDuration) * 2e-16)
    }

    private func nearCutBoundary(_ dense: TimeMap, _ s: Double) -> Bool {
        dense.cuts.contains { abs(s - $0.start) < Self.ds || abs(s - $0.end) < Self.ds }
    }

    // MARK: - Sparse vs dense equivalence fuzz

    @Test func sparseMatchesDenseFuzz() {
        var rng = SplitMix64(seed: 0xA11_5EED)
        for caseIndex in 0..<40 {
            let dense = randomMap(&rng)
            let sparse = SparseTimeMapIndex(dense)
            let tol = outTol(dense)
            #expect(abs(dense.outputDuration - sparse.outputDuration) <= tol,
                    "case \(caseIndex) outputDuration")
            // Structural storage bound: spans ≤ 1 + 2·cuts + 4·ramps.
            #expect(sparse.segmentCount <= 2 + 2 * dense.cuts.count + 4 * dense.ramps.count,
                    "case \(caseIndex) segmentCount \(sparse.segmentCount)")
            #expect(sparse.retainedKnots <= 300 * max(1, dense.ramps.count),
                    "case \(caseIndex) retainedKnots \(sparse.retainedKnots)")

            var points: [Double] = []
            for _ in 0..<400 { points.append(rng.double(dense.trimStart - 1, dense.trimEnd + 1)) }
            // Lattice-aligned points and every edit boundary ± tick fractions.
            let n = Int(((dense.trimEnd - dense.trimStart) / Self.ds).rounded(.up))
            if n > 0 {
                for k in stride(from: 0, through: n, by: max(1, n / 50)) {
                    points.append(dense.trimStart + Double(k) * Self.ds)
                }
            }
            for c in dense.cuts {
                for base in [c.start, c.end] {
                    points.append(contentsOf: [base - Self.ds, base - Self.ds * 0.25, base, base + 1e-7, base + Self.ds])
                }
            }
            for r in dense.ramps {
                let w = max(min(0.5, (r.end - r.start) / 4), 0.01)
                for base in [r.start, r.start + w, r.end - w, r.end] { points.append(base) }
            }

            for s in points {
                let dOut = dense.output(atSource: s)
                let sOut = sparse.output(atSource: s)
                #expect(abs(dOut - sOut) <= tol, "case \(caseIndex) output at \(s): \(dOut) vs \(sOut)")
                #expect(sOut.isFinite, "case \(caseIndex) finite output at \(s)")
                if dense.isCut(s) || nearCutBoundary(dense, s) { continue }
                let dSrc = dense.source(atOutput: dOut)
                let sSrc = sparse.source(atOutput: dOut)
                // One-tick tolerance absorbs a possible single-tick search
                // difference where output error crosses the seam epsilon.
                #expect(abs(dSrc - sSrc) <= Self.ds * 1.5,
                        "case \(caseIndex) inverse at \(s): \(dSrc) vs \(sSrc)")
                let dSpeed = dense.speed(atOutput: dOut)
                let sSpeed = sparse.speed(atOutput: dOut)
                // Speed is a 0.01 s finite difference, so the one-tick source
                // tolerance above maps to ≲1.3 here; this still catches any
                // gross (factor-level) speed error.
                #expect(abs(dSpeed - sSpeed) <= 1.3,
                        "case \(caseIndex) speed at \(s): \(dSpeed) vs \(sSpeed)")
            }
        }
    }

    @Test func sparseSelectsRightSideAtCutSeams() {
        let maps = [
            TimeMap(sourceDuration: 20, cuts: [.init(start: 2, end: 8), .init(start: 8, end: 10)]),
            TimeMap(sourceDuration: 30, trimStart: 1.5, trimEnd: 29.5,
                    cuts: [.init(start: 3.25, end: 3.75), .init(start: 20, end: 29.5)]),
            TimeMap(sourceDuration: 10, cuts: [.init(start: 0, end: 4)]),
        ]
        for dense in maps {
            let sparse = SparseTimeMapIndex(dense)
            for cut in dense.cuts where cut.end > cut.start {
                let seam = sparse.output(atSource: cut.start)
                let atSeam = sparse.source(atOutput: seam)
                #expect(atSeam >= cut.end - Self.ds * 1.01, "seam \(cut) resolved to \(atSeam)")
                if seam > 0 {
                    #expect(sparse.source(atOutput: seam - 0.001) < cut.start + Self.ds,
                            "before seam \(cut) resolved right")
                }
            }
            // Endpoints agree with dense.
            #expect(abs(sparse.source(atOutput: -1) - dense.source(atOutput: -1)) < 1e-12)
            #expect(abs(sparse.source(atOutput: dense.outputDuration + 100)
                        - dense.source(atOutput: dense.outputDuration + 100)) < 1e-9)
        }
    }

    @Test func sparseStorageDependsOnEditsNotDuration() {
        // 2 h take, 1 ramp + 1 cut: dense would hold 1,728,001 Doubles.
        let dense = TimeMap(sourceDuration: 7200,
                            ramps: [.init(start: 12, end: 6000, speed: 2)],
                            cuts: [.init(start: 6100, end: 6200)])
        let sparse = SparseTimeMapIndex(dense)
        #expect(sparse.denseTickCount == 1_728_001)
        let denseBytes = sparse.denseTickCount * 8
        #expect(sparse.estimatedStorageBytes < denseBytes / 100,
                "sparse \(sparse.estimatedStorageBytes)B vs dense \(denseBytes)B")
        #expect(abs(dense.outputDuration - sparse.outputDuration) < 1e-4)
    }

    @Test func sparseNoEditsIsOneSpan() {
        for dur in [60.0, 600, 3600] {
            let dense = TimeMap(sourceDuration: dur)
            let sparse = SparseTimeMapIndex(dense)
            #expect(sparse.segmentCount == 1, "dur \(dur)")
            #expect(sparse.retainedKnots == 0, "dur \(dur)")
            #expect(abs(dense.outputDuration - sparse.outputDuration) < 1e-6, "dur \(dur)")
        }
    }

    @Test func sparseHostileInputsMatchDenseEmptyOrFiltered() {
        // Non-finite trim start: dense out = [0]; source falls back to 0.
        let nanTrim = TimeMap(sourceDuration: 10, trimStart: .nan, trimEnd: 5)
        let s1 = SparseTimeMapIndex(nanTrim)
        #expect(s1.outputDuration == 0)
        #expect(s1.output(atSource: 1) == 0)
        #expect(s1.source(atOutput: 1) == nanTrim.source(atOutput: 1))

        // Inverted trim: empty index, source resolves to trimStart.
        let inverted = TimeMap(sourceDuration: 10, trimStart: 8, trimEnd: 2)
        let s2 = SparseTimeMapIndex(inverted)
        #expect(s2.outputDuration == inverted.outputDuration)
        #expect(s2.source(atOutput: 1) == inverted.source(atOutput: 1))

        // Hostile ramps/cuts are filtered identically to dense.
        var rng = SplitMix64(seed: 42)
        let nasty = TimeMap(sourceDuration: 30,
                            ramps: [.init(start: 1, end: 5, speed: .nan),
                                    .init(start: 2, end: 6, speed: 0),
                                    .init(start: 3, end: 7, speed: -2),
                                    .init(start: 8, end: 20, speed: 3)],
                            cuts: [.init(start: 25, end: 20), .init(start: 10, end: 12)])
        let s3 = SparseTimeMapIndex(nasty)
        for _ in 0..<200 {
            let s = rng.double(-1, 31)
            #expect(abs(nasty.output(atSource: s) - s3.output(atSource: s)) <= outTol(nasty),
                    "hostile-filtered output at \(s)")
        }

        // Over-ceiling trim (dense allocates nothing past 24 h): both empty.
        let huge = TimeMap(sourceDuration: 1e9, trimStart: 0, trimEnd: 1e7)
        let s4 = SparseTimeMapIndex(huge)
        #expect(s4.outputDuration == huge.outputDuration)
        #expect(s4.source(atOutput: 3) == huge.source(atOutput: 3))

        // Zero duration.
        let zero = TimeMap(sourceDuration: 0)
        let s5 = SparseTimeMapIndex(zero)
        #expect(s5.outputDuration == 0 && s5.segmentCount == 0)
        #expect(s5.source(atOutput: 0) == zero.source(atOutput: 0))
    }

    // MARK: - StreamingAudioBuffer vs whole-buffer reference

    private func syntheticSignal(_ n: Int, seed: UInt64) -> [Float] {
        var rng = SplitMix64(seed: seed)
        var out: [Float] = []
        out.reserveCapacity(n)
        for i in 0..<n {
            let t = Double(i) / 48000
            let tone = 0.5 * sin(2 * Double.pi * 440 * t) + 0.3 * sin(2 * Double.pi * 997 * t)
            let noise = (Double(rng.next() >> 11) / Double(1 << 53) - 0.5) * 0.2
            out.append(Float(tone + noise))
        }
        return out
    }

    /// Feeds `signal` in irregular pieces (crossing every chunk boundary
    /// shape) and returns the filled buffer.
    private func fillMono(_ signal: [Float], chunkFrames: Int,
                          retention: StreamingAudioBuffer.Retention) -> StreamingAudioBuffer {
        var buf = StreamingAudioBuffer(channelCount: 1, chunkFrames: chunkFrames, retention: retention)!
        let pieces = [1, 7, 13, chunkFrames, 3, chunkFrames + 1, 250, 2]
        var i = 0, p = 0
        while i < signal.count {
            let take = min(pieces[p % pieces.count], signal.count - i)
            // Mutating calls bind to a local first: #expect's macro capture
            // makes `$0`-style captures immutable for mutating members.
            let appended = buf.appendMono(signal[i..<(i + take)])
            #expect(appended)
            i += take
            p += 1
        }
        return buf
    }

    @Test func streamingWindowsMatchWholeBufferMono() {
        for (n, chunk) in [(0, 16), (1, 1), (15, 16), (16, 16), (17, 16), (1000, 7), (5000, 480)] {
            let signal = syntheticSignal(n, seed: UInt64(n + 1))
            let buf = fillMono(signal, chunkFrames: chunk, retention: .unbounded)
            #expect(buf.totalFrames == Int64(n), "n=\(n)")
            #expect(buf.window(from: 0, to: Int64(n))?.left == signal, "whole n=\(n) chunk=\(chunk)")
            // Boundary-focused windows: chunk seams, single frames, empty range.
            for f in [0, 1, chunk - 1, chunk, chunk + 1, n / 2, max(0, n - 1)] where f >= 0 && f <= n {
                if f + 1 <= n {
                    #expect(buf.window(from: Int64(f), to: Int64(f + 1))?.left == Array(signal[f..<(f + 1)]),
                            "single frame \(f) n=\(n)")
                }
                #expect(buf.window(from: Int64(f), to: Int64(f))?.left == [], "empty at \(f) n=\(n)")
            }
            for (a, b) in [(0, n), (n / 3, (2 * n) / 3), (max(0, n - 3), n)] where a <= b {
                #expect(buf.window(from: Int64(a), to: Int64(b))?.left == Array(signal[a..<b]),
                        "span \(a)..<\(b) n=\(n)")
            }
            // Out-of-range is nil, never padded.
            #expect(buf.window(from: -1, to: 1) == nil)
            #expect(buf.window(from: 0, to: Int64(n) + 1) == nil)
            #expect(n == 0 || buf.window(from: Int64(n), to: 0) == nil) // inverted; n=0 is the empty range
            #expect(buf.clampedWindow(from: -100, to: Int64(n) + 100)?.left == signal)
        }
    }

    @Test func streamingForEachWindowConcatenatesToWhole() {
        let signal = syntheticSignal(10_001, seed: 7)
        let buf = fillMono(signal, chunkFrames: 333, retention: .unbounded)
        for windowFrames in [1, 7, 333, 48000] {
            var joined: [Float] = []
            var expectedStart: Int64 = 0
            buf.forEachWindow(windowFrames: windowFrames) { w in
                #expect(w.startFrame == expectedStart,
                        "windowFrames=\(windowFrames): window at \(w.startFrame), expected \(expectedStart)")
                expectedStart += Int64(w.left.count)
                joined.append(contentsOf: w.left)
            }
            #expect(joined == signal, "windowFrames=\(windowFrames)")
        }
    }

    @Test func streamingStereoPlanarAndMismatchRejection() {
        let left = syntheticSignal(500, seed: 11)
        let right = syntheticSignal(500, seed: 12)
        var buf = StreamingAudioBuffer(channelCount: 2, chunkFrames: 64, retention: .unbounded)!
        let firstAppend = buf.appendStereo(left: left[0..<200], right: right[0..<200])
        #expect(firstAppend)
        let mismatchAppend = buf.appendStereo(left: left[200..<300], right: right[200..<250])
        #expect(!mismatchAppend) // count mismatch rejected
        #expect(buf.totalFrames == 200) // unchanged on rejection
        let monoAppend = buf.appendMono(left[200..<300])
        #expect(!monoAppend) // mono append on stereo buffer rejected
        let secondAppend = buf.appendStereo(left: left[200..<500], right: right[200..<500])
        #expect(secondAppend)
        let w = buf.window(from: 63, to: 65)
        #expect(w?.left == Array(left[63..<65]) && w?.right == Array(right[63..<65]))
        #expect(buf.window(from: 0, to: 500)?.right == right)
        // Mono buffer rejects stereo appends.
        var mono = StreamingAudioBuffer(channelCount: 1, chunkFrames: 64, retention: .unbounded)!
        let stereoOnMono = mono.appendStereo(left: left[0..<10], right: right[0..<10])
        #expect(!stereoOnMono)
        #expect(mono.totalFrames == 0)
    }

    @Test func streamingRingEvictionBoundsRetention() {
        let signal = syntheticSignal(305, seed: 23)
        let buf = fillMono(signal, chunkFrames: 100, retention: .ring(maxChunks: 3))
        // 4 chunks were produced (100/100/100/5); ring keeps the newest 3.
        #expect(buf.firstRetainedFrame == 100)
        #expect(buf.retainedChunkCount == 3)
        #expect(buf.retainedBytes == 205 * 4)
        #expect(buf.window(from: 0, to: 50) == nil) // evicted: loud nil, no padding
        #expect(buf.window(from: 100, to: 305)?.left == Array(signal[100..<305]))
        #expect(!buf.isAvailable(from: 99, to: 305))
        #expect(buf.isAvailable(from: 100, to: 305))
        let clamped = buf.clampedWindow(from: 0, to: 150)
        #expect(clamped?.startFrame == 100)
        #expect(clamped?.left == Array(signal[100..<150]))
        // forEachWindow starts at the first retained frame (gap is visible).
        var firstStart: Int64 = -1
        buf.forEachWindow(windowFrames: 100) { w in if firstStart < 0 { firstStart = w.startFrame } }
        #expect(firstStart == 100)
    }

    @Test func streamingConfigValidationAndBoundArithmetic() {
        let badChannels: StreamingAudioBuffer? = StreamingAudioBuffer(channelCount: 3)
        #expect(badChannels == nil)
        let badChunk: StreamingAudioBuffer? = StreamingAudioBuffer(channelCount: 1, chunkFrames: 0)
        #expect(badChunk == nil)
        let badRing: StreamingAudioBuffer? = StreamingAudioBuffer(channelCount: 2, chunkFrames: 48000, retention: .ring(maxChunks: 0))
        #expect(badRing == nil)
        // Production ring bound: 64 one-second stereo chunks = 24.6 MB,
        // constant for any program length (plan §12.2, 8 GB target).
        let ringBytes: Int = 64 * 48_000 * 2 * 4
        #expect(ringBytes == 24_576_000)
        // Mono retained payload is exactly frames × 4 B when nothing evicted.
        let signal = syntheticSignal(1234, seed: 99)
        let buf = fillMono(signal, chunkFrames: 100, retention: .unbounded)
        #expect(buf.retainedBytes == signal.count * 4)
    }
}
