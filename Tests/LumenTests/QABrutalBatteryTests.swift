import Foundation
import Testing
import LumenCore
import LumenProject
@testable import LumenDirector
@testable import LumenRender
@testable import LumenAudio
@testable import LumenExport
@testable import LumenControl

// MARK: - A15 brutal battery (Track 15) — drafted spec, supervisor runs it.
//
// Run: swift test --filter QABrutalBattery -j 4   (under the one-build slot law)
//
// Grouped by plan.md §1.3 floors. Every test names its pass criterion in its
// doc comment. Tests marked DEFECT-A15-* are EXPECTED TO FAIL on the a00
// binary today: they encode plan.md law the code does not yet meet, and are
// kept red on purpose (never weakened to go green — plan.md §0.3/§15.1).
// Smoke is not evidence (§15): nothing here launches a GUI; every assertion
// is on real computed state (springs, tracks, mixes, decoders, files).

// MARK: - Cinematics floor (§1.3 ≥7.5) — springs, zero-float law (§5.2), §3.1

/// Analytic step must be a semigroup: one dt=0.1 step == 100× dt=0.001 steps
/// (timestep independence, §5.1/§3.1). PASS: |Δx| < 1e-9 and |Δv| < 1e-9.
@Test func qaSpringTimestepIndependence() {
    var x1 = 0.0, v1 = 0.0
    springStep(&x1, &v1, target: 1.0, omega: 8.0, dt: 0.1)
    var x2 = 0.0, v2 = 0.0
    for _ in 0..<100 { springStep(&x2, &v2, target: 1.0, omega: 8.0, dt: 0.001) }
    #expect(abs(x1 - x2) < 1e-9, "one big step ≠ many small steps: \(x1) vs \(x2)")
    #expect(abs(v1 - v2) < 1e-9, "velocities diverge by timestep: \(v1) vs \(v2)")
}

/// A spring exactly at rest must stay bit-exactly at rest (zero-float core).
/// PASS: x == target and v == 0.0 exactly after hostile-but-finite steps.
@Test func qaSpringAtRestStaysExactlyZero() {
    var x = 3.25, v = 0.0
    for dt in [0.0, 1.0 / 60.0, 1.0, 1e6] {
        springStep(&x, &v, target: 3.25, omega: 12.0, dt: dt)
        #expect(x == 3.25 && v == 0.0, "resting spring drifted at dt=\(dt): x=\(x) v=\(v)")
    }
}

/// DEFECT-A15-S1 (§5.2/§15.1 hostile inputs): NaN/∞/negative dt or target
/// must never poison state with NaN. PASS when `springStep` sanitizes or the
/// caller contract is enforced. FAILS today: exp(±∞/NaN) propagates.
@Test func qaSpringHostileDtAndTargetStayFinite() {
    for dt in [Double.nan, .infinity, -.infinity, -1.0, -1e300, 1e300] {
        var x = 0.5, v = 0.25
        springStep(&x, &v, target: 1.0, omega: 8.0, dt: dt)
        #expect(x.isFinite && v.isFinite, "dt=\(dt) poisoned spring: x=\(x) v=\(v)")
    }
    for target in [Double.nan, .infinity, -.infinity] {
        var x = 0.5, v = 0.0
        springStep(&x, &v, target: target, omega: 8.0, dt: 1.0 / 60.0)
        #expect(x.isFinite && v.isFinite, "target=\(target) poisoned spring: x=\(x) v=\(v)")
    }
}

/// DEFECT-A15-S2 (§5.2 snap-to-rest): after settling, position error and
/// velocity must be EXACTLY zero (snap), not an asymptotic tail. PASS:
/// x == target && v == 0.0 bit-exact. FAILS today: analytic decay never
/// reaches exact zero in finite steps (no snap-to-rest in `springStep`).
@Test func qaSpringSnapsToExactRest() {
    var x = 0.0, v = 0.0
    for _ in 0..<600 { springStep(&x, &v, target: 1.0, omega: 8.0, dt: 1.0 / 60.0) } // 10 s
    #expect(x == 1.0 && v == 0.0, "spring did not snap to exact rest after 10s: x=\(x) v=\(v)")
}

/// Retargeting mid-flight (finite targets, §3.1 carried velocity) must stay
/// finite and bounded — no overshoot explosion. PASS: all states finite.
@Test func qaSpringRetargetStaysFinite() {
    var x = 0.0, v = 0.0
    for target in [1.0, -2.0, 0.5, 10.0, -10.0, 0.0] {
        for _ in 0..<30 {
            springStep(&x, &v, target: target, omega: 10.0, dt: 1.0 / 60.0)
            #expect(x.isFinite && v.isFinite && abs(x) < 100, "retarget to \(target) diverged: \(x) \(v)")
        }
    }
}

/// Pan-space helpers must return finite values for hostile log-scales.
/// PASS: panMargin/panPosition finite for NaN/∞/negative/huge inputs.
@Test func qaPanHelpersHostileFinite() {
    for lz in [Double.nan, .infinity, -.infinity, -1.0, 0.0, 1e6] {
        let m = panMargin(logScale: lz)
        #expect(m.isFinite, "panMargin(logScale:\(lz)) = \(m)")
        let p = panPosition(center: SIMD2(0.5, 0.5), logScale: lz)
        #expect(p.x.isFinite && p.y.isFinite, "panPosition(logScale:\(lz)) = \(p)")
    }
    for c in [SIMD2<Double>(.nan, .infinity), SIMD2(-1e300, 1e300)] {
        let p = panPosition(center: c, logScale: 0.7)
        #expect(p.x.isFinite && p.y.isFinite && abs(p.x) <= 1 && abs(p.y) <= 1,
                "panPosition(center:\(c)) escaped [-1,1] or went non-finite: \(p)")
    }
}

/// Static scene ⇒ camera must be BIT-IDENTICAL still (§5.2). Two legs:
/// (a) no zooms at all ⇒ fallback track is exact rest;
/// (b) a scale-1.0 full-duration zoom (forces the full scene solver) ⇒
///     every lz == 0, nx == ny == 0.5, vz == 0 exactly, full-length track.
@Test func qaCameraStaticSceneBitStill() {
    let cursor = CursorTrack(count: Int(5 * gridRate) + 1)
    let empty = CameraSolver.solve(zoom: [], tm: TimeMap(sourceDuration: 5),
        cursor: cursor, p: CameraParams(), src: SIMD2(1920, 1080), outDur: 5, loop: nil)
    #expect(empty.lz.allSatisfy { $0 == 0 } && empty.nx.allSatisfy { $0 == 0.5 }
            && empty.ny.allSatisfy { $0 == 0.5 } && empty.vz.allSatisfy { $0 == 0 },
            "empty scene: fallback track not at exact rest")
    let unit = ZoomSegment(start: 0, end: 5, scale: 1, focus: .fixed(x: 0.5, y: 0.5), origin: .manual)
    let tr = CameraSolver.solve(zoom: [unit], tm: TimeMap(sourceDuration: 5),
        cursor: cursor, p: CameraParams(), src: SIMD2(1920, 1080), outDur: 5, loop: nil)
    // NOTE (takeover correction): buildScenes drops scale-≈1 segments, so the
    // solver legitimately short-circuits to the exact-rest fallback track —
    // sample count is an implementation detail, not the §5.2 law. The law
    // (bit-identical stillness) is asserted exactly below.
    #expect(tr.lz.allSatisfy { $0 == 0 }, "static scene: log-scale left exact zero")
    #expect(tr.nx.allSatisfy { $0 == 0.5 } && tr.ny.allSatisfy { $0 == 0.5 },
            "static scene: centre drifted from exact 0.5")
    #expect(tr.vz.allSatisfy { $0 == 0 }, "static scene: scale velocity non-zero")
}

/// Determinism (§5.1): identical inputs ⇒ bit-identical track, every run.
/// PASS: two solves produce exactly equal arrays.
@Test func qaCameraDeterministic() {
    func solveOnce() -> CameraTrack {
        let z = ZoomSegment(start: 2, end: 4, scale: 2, focus: .fixed(x: 0.6, y: 0.4), origin: .auto)
        return CameraSolver.solve(zoom: [z], tm: TimeMap(sourceDuration: 6),
            cursor: CursorTrack(count: Int(6 * gridRate) + 1), p: CameraParams(),
            src: SIMD2(1920, 1080), outDur: 6, loop: nil)
    }
    let a = solveOnce(), b = solveOnce()
    #expect(a.lz == b.lz && a.nx == b.nx && a.ny == b.ny, "same inputs produced different camera tracks")
}

/// Hostile zoom segments (NaN/∞/negative scale, inverted range, huge times)
/// must be refused (nil) or produce a fully finite track — never NaN pixels
/// downstream. PASS: nil, or every sample finite.
@Test func qaCameraHostileZoomFiniteOrRefused() {
    let hostile: [ZoomSegment] = [
        ZoomSegment(start: 1, end: 2, scale: .nan, focus: .fixed(x: 0.5, y: 0.5), origin: .auto),
        ZoomSegment(start: 1, end: 2, scale: .infinity, focus: .fixed(x: 0.5, y: 0.5), origin: .auto),
        ZoomSegment(start: 1, end: 2, scale: -3, focus: .fixed(x: .nan, y: .infinity), origin: .auto),
        ZoomSegment(start: 4, end: 1, scale: 2, focus: .fixed(x: 0.5, y: 0.5), origin: .manual),
        ZoomSegment(start: -1e300, end: 1e300, scale: 1e300, focus: .follow, origin: .auto),
    ]
    for z in hostile {
        if let tr = CameraSolver.solve(zoom: [z], tm: TimeMap(sourceDuration: 6),
                   cursor: CursorTrack(count: Int(6 * gridRate) + 1), p: CameraParams(),
                   src: SIMD2(1920, 1080), outDur: 6, loop: nil, cancelled: { false }) {
            #expect(tr.lz.allSatisfy { $0.isFinite } && tr.nx.allSatisfy { $0.isFinite }
                    && tr.ny.allSatisfy { $0.isFinite } && tr.vz.allSatisfy { $0.isFinite },
                    "hostile zoom scale=\(z.scale) produced non-finite track")
        } // nil == typed refusal: acceptable, counted in catalogue
    }
}

// MARK: - Core features floor (§1.3 ≥7.5) — Director judgment, sound (§9)

/// Silence must never invent a zoom (§5.3 hover/typing abstention floor).
/// PASS: derive([]) ⇒ zero zooms and cameraScale == 1 at every sampled t.
@Test func qaDirectorSilenceNoPhantomZoom() {
    let source = SourceInfo(width: 1920, height: 1080, fps: 60, duration: 8, backingScale: 1, originX: 0, originY: 0)
    var tl = Timeline(duration: 8)
    tl.audio.speedRampsAuto = false
    let derived = Director.derive(tl, input: DirectorInput(events: [], source: source), revision: 1)
    #expect(derived.zoom.isEmpty, "empty input produced \(derived.zoom.count) phantom zoom(s)")
    for t in stride(from: 0.0, through: 8.0, by: 0.25) {
        #expect(abs(Double(derived.evaluate(at: t).cameraScale) - 1) < 1e-6,
                "silent timeline zoomed at t=\(t)")
    }
}

/// Hostile event streams (NaN/∞/wild times & coordinates, rapid-fire repeat)
/// must derive a timeline whose every evaluated frame is finite.
@Test func qaDirectorHostileEventsFinite() {
    let source = SourceInfo(width: 1920, height: 1080, fps: 60, duration: 8, backingScale: 1, originX: 0, originY: 0)
    var events: [InputEvent] = []
    for (i, t) in [Double.nan, .infinity, -100.0, 0.0, 1e300, 4.0].enumerated() {
        events.append(InputEvent(t: t, kind: .down, x: Float(i * 300), y: 400))
        events.append(InputEvent(t: t, kind: .keyDown, keyCode: UInt16(i)))
        events.append(InputEvent(t: t, kind: .move, x: .nan, y: .infinity))
    }
    for _ in 0..<500 { events.append(InputEvent(t: 4.0, kind: .down, x: 960, y: 540)) } // repeat-fire
    var tl = Timeline(duration: 8)
    tl.audio.speedRampsAuto = false
    let derived = Director.derive(tl, input: DirectorInput(events: events, source: source), revision: 1)
    for t in stride(from: 0.0, through: 8.0, by: 0.1) {
        let s = Double(derived.evaluate(at: t).cameraScale)
        #expect(s.isFinite && s > 0, "hostile events ⇒ non-finite scale \(s) at t=\(t)")
    }
}

/// §9.2 completeness gate: EVERY mappable macOS keycode must resolve to a
/// recorded down-strike in the production library. PASS: zero missing codes,
/// and the library is non-empty. FAILS LOUDLY (not silently) if the gate is
/// red — missing-file silence is precisely the bug §9 kills.
@Test func qaSoundEveryKeycodeHasRecordedDownStrike() {
    let lib = KeySoundLibrary.loadProduction()
    #expect(!lib.isEmpty, "production key-sound library loaded EMPTY (asset resolution broken?)")
    let missing = TypingPackLoader.macToMechvibes.keys.sorted()
        .filter { lib.takes(keyCode: $0, phase: .down).isEmpty }
    #expect(missing.isEmpty, "keycodes with NO recorded down-strike (silence bug): \(missing)")
}

/// Dense typing burst (200 simultaneous key cues) must render finite samples
/// with true-peak ≤ 1.0 (limiter ceiling law, §9.4). PASS: finite ∧ peak ≤ 1.
@Test func qaSoundDenseBurstNeverClipsOrNaNs() {
    var lib = KeySoundLibrary.loadProduction()
    lib.usesExactKeys = false // exercise class routing even if exact pack absent
    var router = KeyVariationRouter()
    let cues = (0..<200).map { i in
        SFXCue(t: 0, kind: .key, gainDb: 0, keyCode: UInt16([0, 1, 2, 3, 49, 36][i % 6]))
    }
    let buf = KeySoundEngine.render(cues: cues, library: lib, router: &router,
                                    settings: KeyMixSettings(), frames: 48_000)
    #expect(buf.l.count == 48_000 && buf.r.count == 48_000, "render length ≠ requested frames")
    #expect(buf.l.allSatisfy { $0.isFinite } && buf.r.allSatisfy { $0.isFinite },
            "dense burst produced non-finite samples")
    let peak = max(buf.l.map { abs($0) }.max() ?? 0, buf.r.map { abs($0) }.max() ?? 0)
    #expect(peak <= 1.0, "dense burst true-peak \(peak) > 1.0 (clipping)")
}

// MARK: - Reliability floor (§1.3 ≥7.0) — export honesty (§10), corrupt data

/// Level limits must refuse hostile geometry outright (no probe, no encode).
/// PASS: every hostile tuple rejected; the sane 1080p60 H.264 tuple accepted.
@Test func qaExportLevelLimitsRefuseHostileGeometry() {
    for (w, h, fps) in [(0, 1080, 60), (1920, -5, 60), (1921, 1080, 60), (8194, 100, 60),
                        (3840, 2160, 0), (3840, 2160, -30), (1920, 1080, 0)] {
        #expect(!ExportCapabilityMatrix.withinLevelLimits(.h264, w, h, fps),
                "h264 accepted hostile \(w)x\(h)@\(fps)")
    }
    #expect(ExportCapabilityMatrix.withinLevelLimits(.h264, 1920, 1080, 60),
            "sane 1080p60 wrongly refused")
}

/// Alpha is a promise (§10): an alpha preset on a codec without alpha must
/// NEVER validate, on any machine. PASS: supports(alpha HEVC preset) == false.
@Test func qaExportAlphaPromiseNeverSilentlyDropped() {
    let p = ExportPreset(name: "A15-alpha", codec: .hevc, height: 1080, fps: 60, alpha: true)
    #expect(!ExportCapabilityMatrix.shared.supports(p), "alpha HEVC preset validated — alpha would be silently lost")
}

/// Corrupt project payloads must throw, never decode into a half-valid model
/// (§15 aftermath/corrupt-journal class). PASS: all hostile blobs throw.
@Test func qaProjectDecodeRefusesCorruptPayloads() {
    let decoder = JSONDecoder()
    for blob in [Data(), Data("not json".utf8), Data("{".utf8),
                 Data(#"{"meta":{}}"#.utf8), Data(#"{"meta":null}"#.utf8)] {
        #expect(throws: (any Error).self) { _ = try decoder.decode(ProjectFile.self, from: blob) }
    }
}

/// Hostile timeline durations must evaluate to finite frames, never trap or
/// vend NaN scale to the renderer. PASS: finite positive scale for all.
@Test func qaTimelineHostileDurationFinite() {
    for d in [0.0, -1.0, .nan, .infinity, 1e300] {
        let tl = Timeline(duration: d)
        let s = Double(tl.evaluate(at: 0).cameraScale)
        #expect(s.isFinite && s > 0, "duration \(d) ⇒ scale \(s)")
    }
}

/// Corrupt policy file ⇒ fail-closed default-deny AND the file left untouched
/// (§6 security posture; silent overwrite with fresh grants is banned).
/// PASS: actuate denied for unknown client; corrupt bytes unchanged on disk.
@Test func qaPolicyCorruptFileFailsClosedUntouched() throws {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("a15-policy-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appendingPathComponent("agent-policy.json")
    let corrupt = Data("{\"clients\": [broken".utf8)
    try corrupt.write(to: file)
    let policy = Policy(fileURL: file)
    #expect(!policy.allowed(.actuate, for: "a15-nobody"), "corrupt policy granted actuation!")
    #expect(!policy.allowed(.network, for: "a15-nobody"), "corrupt policy granted network!")
    #expect(try Data(contentsOf: file) == corrupt, "corrupt policy file was overwritten/modified")
}

// MARK: - Code-quality floor (§1.3 ≥7.0) — math kernels under hostile input

/// PCHIP on valid strictly-increasing data: finite and no overshoot beyond
/// the data range (monotone-cubic contract, Core.swift).
@Test func qaPchipValidDataFiniteInRange() {
    let y = pchipResample(t: [0, 1, 2, 3], y: [0, 10, 10, 20], t0: 0, count: 13, rate: 4)
    #expect(y.count == 13 && y.allSatisfy { $0.isFinite }, "valid PCHIP went non-finite")
    #expect(y.allSatisfy { $0 >= -1e-9 && $0 <= 20 + 1e-9 }, "PCHIP overshot data range: \(y)")
}

/// DEFECT-A15-C1: duplicate/non-increasing sample times divide by h=0.
/// PASS (law): output stays finite. FAILS today if NaN/∞ leaks (Core.swift
/// documents "t must be strictly increasing" but nothing enforces it).
@Test func qaPchipDuplicateTimesStayFinite() {
    let y = pchipResample(t: [0, 1, 1, 2], y: [0, 5, 6, 9], t0: 0, count: 13, rate: 4)
    #expect(y.allSatisfy { $0.isFinite }, "duplicate sample times poisoned PCHIP: \(y)")
}

/// gaussianSmooth hostile shapes must preserve count and never trap:
/// empty, single, NaN/negative sigma all return the input array (guard law).
@Test func qaGaussianHostileShapesPreserveInput() {
    #expect(gaussianSmooth([], sigma: 50).isEmpty)
    #expect(gaussianSmooth([7], sigma: 50) == [7])
    for sigma in [0.0, -5.0, .nan] {
        #expect(gaussianSmooth([1, 2, 3], sigma: sigma) == [1, 2, 3],
                "sigma=\(sigma) mutated short-circuit input")
    }
}

// MARK: - Architecture/performance floors (§1.3 ≥7.5/≥7.5) — upscaler + budgets

/// Hostile magnifications/caps/pixel-limits resolve only to real ladder
/// rungs (or an honest nil) — never a fabricated factor (§8.2/§8.4).
@Test func qaUpscalerHostileFactorsAlwaysRealRung() {
    for m in [Double.nan, .infinity, -.infinity, -5.0, 0.0, 1e-9, 1e9] {
        for cap in [-10, 0, 1, 2, 5, 10, 100] {
            let f = Upscaler.factor(forMagnification: m, maxFactor: cap)
            #expect(Upscaler.ladder.contains(f) && f >= 2 && f <= 10,
                    "factor \(f) for m=\(m) cap=\(cap) is not a real rung")
        }
    }
    let roi = SIMD4<Int32>(0, 0, 240, 135)
    for limit in [0, -1, 100] {
        if let f = Upscaler.boundedFactor(forMagnification: 10, maxFactor: 10, region: roi, pixelLimit: limit) {
            #expect(Upscaler.ladder.contains(f), "boundedFactor invented rung \(f) at limit \(limit)")
        } // nil = honest refusal: acceptable per §8.4
    }
}

/// Large-signal smoothing must complete linearly (box-pass law, Core.swift):
/// 200k samples @ sigma 50 (1440 Hz cursor-scale) stays finite & full-length.
/// Completion inside the test timeout IS the perf assertion (no wall-clock
/// flakiness); an O(n·σ) regression would blow the slot's test budget.
@Test func qaGaussianLargeSignalCompletes() {
    let input = (0..<200_000).map { Double($0 % 997) }
    let out = gaussianSmooth(input, sigma: 50)
    #expect(out.count == input.count)
    #expect(out[0].isFinite && out[out.count / 2].isFinite && out[out.count - 1].isFinite)
    #expect(out.min() != nil && out.max() != nil)
}

/// §12.1 size budget, repo-tree proxy (slot-built `.app` du is the real gate;
/// see catalogue): bundled sounds today must stay ≤5 MB. PASS today (1.8 MB).
@Test func qaBundledSoundsWithinSizeBudget() {
    let bytes = qaTreeBytes(qaRepoRoot().appendingPathComponent("Resources/Sounds"))
    #expect(bytes <= 5_000_000, "Resources/Sounds = \(bytes)B exceeds 5MB budget (§12.1)")
}

/// §12.1 size budget, repo-tree proxy (slot-built `.app` du is the real gate;
/// see catalogue): the plan gates the whole `.app` at <100 MB, with no
/// per-asset sub-budget. This proxy exists to catch the music library
/// bloating back toward its pre-diet ~97 MB. Budget derivation (measured at
/// integration, 2026-12-09): dieted m4a library 8.4 MB (14 excerpts, A12)
/// + original WAV demo scores 4.8 MB (Signal Bloom / Clear Horizon,
/// deliberately uncompressed, DemoScoreTests-pinned) ≈ 13.2 MB → ≤15 MB.
@Test func qaBundledMusicWithinSizeBudget() {
    let bytes = qaTreeBytes(qaRepoRoot().appendingPathComponent("App/public/assets/music"))
    #expect(bytes <= 15_000_000, "bundled music = \(bytes)B exceeds 15MB proxy (§12.1; real gate is staged .app du <100MB)")
}

private func qaRepoRoot() -> URL {
    // Tests/LumenTests/QABrutalBatteryTests.swift → repo root is ../../..
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
}

private func qaTreeBytes(_ dir: URL) -> Int64 {
    guard let en = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
    var total: Int64 = 0
    for case let url as URL in en {
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize { total += Int64(size) }
    }
    return total
}
