#!/usr/bin/env python3
"""A11 streaming memory/complexity harness (plan.md S12.2).

Real arithmetic, no simulations of convenience numbers:
- Dense TimeMap: one Double per 1/240 s tick (Sources/LumenProject/Models.swift
  TimeMap.rebuild, ds line). Sparse estimate mirrors
  SparseTimeMapIndex.estimatedStorageBytes constants exactly
  (16 + spans*64 + knotArrays*16 + knots*8).
- Derived tracks: element sizes/rates read from Sources/LumenProject/Derived.swift
  and Sources/LumenDirector/{Camera,Cursor}.swift (cited per row).
- Audio: 48 kHz Float32 (Sources/LumenAudio/AudioIO.swift fs); cross-checked
  against Docs/Part-05/5E-audio.md's "~659 MiB/hr mono" claim.
- Numerical equivalence: a faithful Python port of BOTH the dense rebuild
  and SparseTimeMapIndex (same midpoint lattice, fade law, seam epsilon)
  measures actual float-accumulation divergence. Python floats are IEEE-754
  doubles, so accumulation order effects match Swift's.

Run: python3 Tools/streaming-harness/memory_math.py
Writes REPORT.md next to this script; exits nonzero if any assertion fails.
"""
import math
import os
import random
import sys

DS = 1.0 / 240.0  # Models.swift TimeMap.ds
MAX_TRIM = 24 * 3600  # Models.swift dense guard (24h ceiling)
MIB = 1048576.0

# --------------------------------------------------------------------------
# Faithful ports
# --------------------------------------------------------------------------

def smoothstep(x):
    t = min(max(x, 0.0), 1.0)
    return t * t * (3 - 2 * t)


def lower_bound(count, pred):
    lo, hi = 0, count
    while lo < hi:
        mid = (lo + hi) // 2
        if pred(mid):
            hi = mid
        else:
            lo = mid + 1
    return lo


class DenseMap:
    """Port of TimeMap.rebuild()/output/source (Models.swift)."""

    def __init__(self, trim_start, trim_end, ramps=(), cuts=()):
        self.trim_start = trim_start
        self.trim_end = trim_end
        self.cuts_raw = list(cuts)
        ticks_f = (trim_end - trim_start) / DS
        ticks_f = math.ceil(ticks_f) if math.isfinite(ticks_f) else float("nan")
        if not (math.isfinite(trim_start) and math.isfinite(trim_end)
                and math.isfinite(ticks_f) and ticks_f >= 0
                and ticks_f <= MAX_TRIM / DS and trim_end >= trim_start):
            self.out = [0.0]
            return
        n = int(ticks_f)
        o = [0.0] * (n + 1)
        rs = sorted([r for r in ramps if all(map(math.isfinite, r[:2])) and r[1] > r[0]
                     and math.isfinite(r[2]) and r[2] > 0], key=lambda r: r[0])
        cs = sorted([c for c in cuts if all(map(math.isfinite, c)) and c[1] > c[0]],
                    key=lambda c: c[0])
        j = jc = 0
        for i in range(n):
            s = trim_start + (i + 0.5) * DS
            while jc < len(cs) and cs[jc][1] <= s:
                jc += 1
            if jc < len(cs) and s >= cs[jc][0]:
                o[i + 1] = o[i]
                continue
            while j < len(rs) and rs[j][1] < s:
                j += 1
            m = 1.0
            if j < len(rs) and s >= rs[j][0]:
                r0, r1, sp = rs[j]
                w = max(min(0.5, (r1 - r0) / 4), 0.01)
                m = 1 + (sp - 1) * smoothstep((s - r0) / w) * smoothstep((r1 - s) / w)
            o[i + 1] = o[i] + DS / m
        self.out = o

    @property
    def output_duration(self):
        return self.out[-1] if self.out else 0.0

    def output(self, s):
        if not math.isfinite(s):
            return 0.0
        f = (s - self.trim_start) / DS
        if not math.isfinite(f) or f <= 0:
            return 0.0
        if f >= max(len(self.out) - 1, 0):
            return self.out[-1] if self.out else 0.0
        i = int(f)
        return self.out[i] + (self.out[i + 1] - self.out[i]) * (f - i)

    def source(self, t):
        if not (math.isfinite(t) and math.isfinite(self.trim_start) and len(self.out) > 1):
            return self.trim_start if math.isfinite(self.trim_start) else 0.0
        if t < 0:
            return self.trim_start
        if t >= self.out[-1]:
            return self.trim_start + (len(self.out) - 1) * DS
        lo, hi = 0, len(self.out) - 1
        eps = DS * 1e-6
        while hi - lo > 1:
            mid = (lo + hi) // 2
            if self.out[mid] <= t + eps:
                lo = mid
            else:
                hi = mid
        span = self.out[lo + 1] - self.out[lo]
        f = min(max((t - self.out[lo]) / span, 0.0), 1.0) if span > 0 else 0.0
        return self.trim_start + (lo + f) * DS


class Span:
    __slots__ = ("first", "end", "out0", "out1", "step", "knots")

    def __init__(self, first, end, out0, out1, step, knots):
        self.first, self.end, self.out0, self.out1 = first, end, out0, out1
        self.step, self.knots = step, knots

    def value(self, tick):
        if self.knots is not None:
            return self.out0 + self.knots[tick - self.first]
        return self.out0 + (tick - self.first) * self.step


class SparseMap:
    """Port of SparseTimeMapIndex (Sources/LumenProject/SparseTimeMapIndex.swift)."""

    def __init__(self, trim_start, trim_end, ramps=(), cuts=()):
        self.trim_start = trim_start
        count = (trim_end - trim_start) / DS
        count = math.ceil(count) if math.isfinite(count) else float("nan")
        if not (math.isfinite(trim_start) and math.isfinite(trim_end)
                and math.isfinite(count) and count >= 0
                and count <= MAX_TRIM / DS):
            self.ticks, self.spans, self.knot_arrays = 0, [], 0
            return
        n = int(count)
        self.ticks = n
        if n == 0:
            self.spans, self.knot_arrays = [], 0
            return
        rs = sorted([r for r in ramps if all(map(math.isfinite, r[:2])) and r[1] > r[0]
                     and math.isfinite(r[2]) and r[2] > 0], key=lambda r: r[0])
        cs = sorted([c for c in cuts if all(map(math.isfinite, c)) and c[1] > c[0]],
                    key=lambda c: c[0])

        def midpoint(i):
            return trim_start + (i + 0.5) * DS

        def boundary(time, strict=False):
            return lower_bound(n, lambda i: midpoint(i) > time if strict else midpoint(i) >= time)

        def fade(r):
            return max(min(0.5, (r[1] - r[0]) / 4), 0.01)

        bounds = {0, n}
        for c in cs:
            bounds.add(boundary(c[0]))
            bounds.add(boundary(c[1]))
        for r in rs:
            w = fade(r)
            bounds.add(boundary(r[0]))
            bounds.add(boundary(r[1], strict=True))
            bounds.add(boundary(r[0] + w))
            bounds.add(boundary(r[1] - w, strict=True))
        ordered = sorted(bounds)
        spans, total, ri, ci, knot_arrays = [], 0.0, 0, 0, 0
        for a, b in zip(ordered, ordered[1:]):
            if b <= a:
                continue
            first, last = midpoint(a), midpoint(b - 1)
            while ci < len(cs) and cs[ci][1] <= first:
                ci += 1
            while ri < len(rs) and rs[ri][1] < first:
                ri += 1
            cut = ci < len(cs) and cs[ci][0] <= first
            ramp = rs[ri] if (ri < len(rs) and rs[ri][0] <= first) else None
            step, knots = DS, None
            if cut:
                step = 0.0
            elif ramp is not None and ramp[2] != 1:
                w = fade(ramp)
                if first >= ramp[0] + w and last <= ramp[1] - w:
                    step = DS / ramp[2]
                else:
                    values, ssum = [0.0], 0.0
                    for i in range(a, b):
                        t = midpoint(i)
                        rate = 1 + (ramp[2] - 1) * smoothstep((t - ramp[0]) / w) \
                            * smoothstep((ramp[1] - t) / w)
                        ssum += DS / rate
                        values.append(ssum)
                    knots = values
                    knot_arrays += 1
            nxt = total + (knots[-1] if knots is not None else (b - a) * step)
            spans.append(Span(a, b, total, nxt, step, knots))
            total = nxt
        self.spans, self.knot_arrays = spans, knot_arrays

    @property
    def output_duration(self):
        return self.spans[-1].out1 if self.spans else 0.0

    @property
    def retained_knots(self):
        return sum(len(s.knots) for s in self.spans if s.knots is not None)

    @property
    def estimated_bytes(self):  # mirrors Swift constants: 16 + spans*64 + knotArrays*16 + knots*8
        return 16 + len(self.spans) * 64 + self.knot_arrays * 16 + self.retained_knots * 8

    def tick_output(self, i):
        if i >= self.ticks:
            return self.output_duration
        idx = lower_bound(len(self.spans), lambda k: self.spans[k].end > i)
        if idx >= len(self.spans):
            return self.output_duration
        return self.spans[idx].value(i)

    def output(self, s):
        if not (math.isfinite(s) and math.isfinite(self.trim_start)):
            return 0.0
        f = (s - self.trim_start) / DS
        if not math.isfinite(f) or f <= 0:
            return 0.0
        if f >= self.ticks:
            return self.output_duration
        i = int(f)
        idx = lower_bound(len(self.spans), lambda k: self.spans[k].end > i)
        if idx >= len(self.spans):
            return self.output_duration
        sp = self.spans[idx]
        return sp.value(i) + (sp.value(i + 1) - sp.value(i)) * (f - i)

    def source(self, t):
        if not (math.isfinite(t) and math.isfinite(self.trim_start) and self.ticks > 0):
            return self.trim_start if math.isfinite(self.trim_start) else 0.0
        if t < 0:
            return self.trim_start
        if t >= self.output_duration:
            return self.trim_start + self.ticks * DS
        lo, hi = 0, self.ticks
        eps = DS * 1e-6
        while hi - lo > 1:
            mid = (lo + hi) // 2
            if self.tick_output(mid) <= t + eps:
                lo = mid
            else:
                hi = mid
        cur = self.tick_output(lo)
        span = self.tick_output(lo + 1) - cur
        f = min(max((t - cur) / span, 0.0), 1.0) if span > 0 else 0.0
        return self.trim_start + (lo + f) * DS


# --------------------------------------------------------------------------
# Numerical equivalence checks (the algorithm the Swift code implements)
# --------------------------------------------------------------------------

FAILURES = []


def check(name, cond, detail=""):
    status = "PASS" if cond else "FAIL"
    print(f"[{status}] {name} {detail}")
    if not cond:
        FAILURES.append(name)


def out_tol(trim_span, out_dur):
    ticks = max(1.0, trim_span / DS)
    return max(1e-6, ticks * max(1.0, out_dur) * 2e-16)


def equiv_case(name, trim_start, trim_end, ramps, cuts, samples=3000, seed=1):
    dense = DenseMap(trim_start, trim_end, ramps, cuts)
    sparse = SparseMap(trim_start, trim_end, ramps, cuts)
    tol = out_tol(trim_end - trim_start, dense.output_duration)
    rng = random.Random(seed)
    max_out = max_src = 0.0
    cuts_sorted = sorted(cuts)
    for _ in range(samples):
        s = rng.uniform(trim_start - 1, trim_end + 1)
        d_out, s_out = dense.output(s), sparse.output(s)
        max_out = max(max_out, abs(d_out - s_out))
        if any(c[0] <= s < c[1] for c in cuts_sorted):
            continue
        if any(abs(s - c[0]) < DS or abs(s - c[1]) < DS for c in cuts_sorted):
            continue
        max_src = max(max_src, abs(dense.source(d_out) - sparse.source(d_out)))
    check(f"{name}: outputDuration within tol", abs(dense.output_duration - sparse.output_duration) <= tol,
          f"diff={abs(dense.output_duration - sparse.output_duration):.3e} tol={tol:.3e}")
    check(f"{name}: sampled output within tol", max_out <= tol,
          f"max={max_out:.3e} tol={tol:.3e}")
    check(f"{name}: sampled inverse within 1.5 ticks (away from seams)", max_src <= DS * 1.5,
          f"max={max_src:.3e}s bound={DS * 1.5:.3e}s")
    return dense, sparse, max_out, max_src


results = {}
results["60s prototype map"] = equiv_case(
    "60s prototype", 0.0, 60.0,
    [(1.34, 3.2, 4), (9, 30, 0.5), (10, 32, 2), (35, 35.012, 8)],
    [(4.234, 8.129), (7, 9), (40.8, 42.3)])
results["edge map (ramp whole trim, cuts at both ends)"] = equiv_case(
    "edge map", 0.0, 10.0, [(0, 10, 8)], [(0, 1), (9, 10)])
results["3600s typical edits"] = equiv_case(
    "3600s", 0.0, 3600.0,
    [(60, 300, 2), (900, 1500, 0.5), (2000, 2040, 4)],
    [(500, 560), (2500, 2501.7), (3590, 3600)], samples=4000, seed=2)

dense_seam = SparseMap(0.0, 20.0, (), [(2, 8), (8, 10)])
seam = dense_seam.output(2.0)
check("cut seam resolves to right side (sparse own boundary)",
      dense_seam.source(seam) >= 10 - DS * 1.01,
      f"source(seam)={dense_seam.source(seam):.6f}")
check("just before seam resolves left",
      dense_seam.source(seam - 0.001) < 2 + DS)

# --------------------------------------------------------------------------
# Memory arithmetic (sources cited in REPORT.md footnotes)
# --------------------------------------------------------------------------

FS = 48000  # AudioIO.fs
# Derived tracks: (name, bytes/sample, rate Hz, source)
TRACKS = [
    ("CameraTrack (11 x Float32)", 11 * 4, 480,
     "Derived.swift CameraTrack arrays; Camera.swift cameraRate=480"),
    ("CursorTrack (4 x Float32 + UInt16)", 4 * 4 + 2, 1440,
     "Derived.swift CursorTrack; Core.swift gridRate=1440"),
    ("DenseCropTrack (SIMD4<Float>)", 4 * 4, 480,
     "Derived.swift DenseCropTrack hz=480"),
    ("LayoutTrack (SIMD16<Float>)", 16 * 4, 120,
     "Derived.swift LayoutTrack rate=120, ResolvedLayout SIMD16"),
    ("duck envelope (Float)", 4, 100, "Derived.swift duck comment 100 Hz"),
    ("face (SIMD3<Float>)", 3 * 4, 30, "Derived.swift face comment 30 Hz"),
    ("placement (UInt8 + Float)", 1 + 4, 60, "Derived.swift PlacementTrack rate=60"),
]


def dense_timemap_bytes(seconds):
    return (math.ceil(seconds / DS) + 1) * 8


def sparse_scenario(cuts_n, ramps_n, ramp_seconds=30.0):
    """Upper-bound span/knot counts for an edit scenario (duration-free):
    spans <= 1 + 2C + 4R; fade ticks per ramp <= 2 * (0.5s*240) + 2 knots."""
    spans = 1 + 2 * cuts_n + 4 * ramps_n
    w = max(min(0.5, ramp_seconds / 4), 0.01)
    knots = ramps_n * 2 * (int(w * 240) + 2)
    knot_arrays = ramps_n * 2
    return 16 + spans * 64 + knot_arrays * 16 + knots * 8, spans, knots


def derived_bytes(seconds):
    return {name: bps * rate * seconds for name, bps, rate, _ in TRACKS}


def mib(b):
    return b / MIB


mono_hour = FS * 3600 * 4
check("mono 48kHz Float32 == 659 MiB/hr (Docs/Part-05/5E-audio.md}",
      abs(mib(mono_hour) - 659.18) < 0.05, f"{mib(mono_hour):.2f} MiB/hr")

DURATIONS = [(10, 600), (30, 1800), (60, 3600)]
SCENARIOS = [("no edits", 0, 0), ("typical (10 cuts, 5 ramps)", 10, 5),
             ("heavy (100 cuts, 50 ramps)", 100, 50)]

# "After" derived projection: 1-second retained chunks for the dense-rate
# tracks (Director wiring is out of A11 scope; see REPORT.md caveats).
DERIVED_CHUNKED_1S = sum(bps * rate for _, bps, rate, _ in
                         [t for t in TRACKS if t[0].startswith(("Camera", "Cursor", "DenseCrop", "Layout"))])
AUDIO_RING_BYTES = 64 * FS * 4 + 64 * FS * 2 * 4  # mono ring64 + stereo ring64, 1s chunks

lines = []
lines.append("# A11 streaming memory report (generated by memory_math.py)\n")
lines.append("Nominal payload bytes (Float32/Float64 storage), not measured RSS. "
             "Swift Array overheads beyond the stated SparseTimeMapIndex estimate constants "
             "are excluded on both sides. Times: 4K60 defaults (60 fps program).\n")
lines.append("## Numerical equivalence (Python port of dense vs sparse integrators)\n")
lines.append("| Case | max |output diff| | tolerance | max |source diff| (away from seams) |")
lines.append("|---|---:|---:|---:|")
for name, (_, _, max_out, max_src) in results.items():
    lines.append(f"| {name} | {max_out:.3e} s | (case tol) | {max_src:.3e} s |")
lines.append("\n## TimeMap dense vs sparse bytes\n")
lines.append("| Duration | Dense (240 Hz) | Sparse: no edits | Sparse: typical | Sparse: heavy |")
for label, secs in DURATIONS:
    row = [f"{label} min", f"{dense_timemap_bytes(secs):,} ({mib(dense_timemap_bytes(secs)):.2f} MiB)"]
    for _, cn, rn in SCENARIOS:
        b, sp, kn = sparse_scenario(cn, rn)
        row.append(f"{b:,} B ({sp} spans, {kn} knots)")
    lines.append("| " + " | ".join(row) + " |")
lines.append("\n## Derived tracks (dense, today)\n")
lines.append("| Track | B/s | 10 min | 30 min | 60 min |")
for name, bps, rate, _src in TRACKS:
    lines.append(f"| {name} | {bps*rate:,} | {mib(bps*rate*600):.2f} MiB | "
                 f"{mib(bps*rate*1800):.2f} MiB | {mib(bps*rate*3600):.2f} MiB |")
tot60 = sum(bps * rate * 3600 for _, bps, rate, _ in TRACKS)
lines.append(f"| **Total dense derived** | **{sum(bps*rate for _,bps,rate,_ in TRACKS):,}** | "
             f"**{mib(tot60/6):.2f} MiB** | **{mib(tot60/2):.2f} MiB** | **{mib(tot60):.2f} MiB** |")
lines.append("\n## Audio: whole-program vs chunked ring\n")
lines.append("| Duration | Whole mono | Whole stereo | Whole (mono+stereo) | Chunked ring retained (const) |")
for label, secs in DURATIONS:
    frames = FS * secs
    lines.append(f"| {label} min | {mib(frames*4):.1f} MiB | {mib(frames*8):.1f} MiB | "
                 f"{mib(frames*12):.1f} MiB | {mib(AUDIO_RING_BYTES):.1f} MiB |")
lines.append("\n## Summary: nominal resident working set, before vs after\n")
lines.append("Before = dense TimeMap + dense derived tracks + whole mono+stereo audio. "
             "After = sparse TimeMap (typical edits) + 1 s chunked-derived projection "
             "(PROJECTED — Director evaluation wiring is not in A11 scope) + "
             "ring-retained chunked audio (this track's StreamingAudioBuffer, 64x1s rings).\n")
lines.append("| Duration | Before | After | Reduction |")
for label, secs in DURATIONS:
    before = dense_timemap_bytes(secs) + sum(derived_bytes(secs).values()) + FS * secs * 12
    sparse_b, _, _ = sparse_scenario(10, 5)
    after = sparse_b + DERIVED_CHUNKED_1S + AUDIO_RING_BYTES
    lines.append(f"| {label} min | {mib(before):.1f} MiB | {mib(after):.1f} MiB | "
                 f"{(1 - after/before)*100:.1f}% |")
lines.append("\n## Rebuild complexity (tick operations per TimeMap mutation)\n")
lines.append("| Duration | Dense rebuild | Sparse build (typical edits: fade ticks + span sort) |")
for label, secs in DURATIONS:
    fade_ticks = 5 * 2 * int(0.5 * 240)
    lines.append(f"| {label} min | {math.ceil(secs/DS):,} ticks | ~{fade_ticks + 41*6:,} ops |")
lines.append("\n## Sources\n")
lines.append("- TimeMap lattice/guard: `Sources/LumenProject/Models.swift` (`ds = 1/240`, 24 h bound).")
lines.append("- Sparse estimate constants: `Sources/LumenProject/SparseTimeMapIndex.swift` `estimatedStorageBytes`.")
for name, bps, rate, src in TRACKS:
    lines.append(f"- {name}: {src}.")
lines.append("- Audio rate/format: `Sources/LumenAudio/AudioIO.swift` (`fs = 48000`, Float32); "
             "659 MiB/hr cross-check: `Docs/Part-05/5E-audio.md`.")
lines.append("- Chunked audio: `Sources/LumenAudio/StreamingAudioBuffer.swift` "
             "(default chunk 48,000 frames = 1 s; ring retention bounds retained bytes).")

out_path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "REPORT.md")
with open(out_path, "w") as fh:
    fh.write("\n".join(lines) + "\n")
print(f"\nWrote {out_path}")

if FAILURES:
    print(f"\nFAILURES: {FAILURES}")
    sys.exit(1)
print("ALL CHECKS PASS")
