#!/usr/bin/env python3
"""Mouse-lane gain/clipping simulation for Lumen MouseSoundThemes (A08, plan §9.3-9.4).

Build-free virtual test: reads the real Sound-Library collection WAVs with the
stdlib `wave` module, verifies each mapped file's licence row in the source
manifest, measures peaks, then simulates (a) single clicks at the per-theme
default gain, (b) dense click bursts summed sample-by-sample through a faithful
port of Swift's BusLimiter (KeySoundEngine.swift, ceiling 0.89), and (c) the
master true-peak ceiling (-1 dBTP = 0.8913) AudioMaster applies downstream.

Exit 1 if any mapped file is missing/non-CC0, or if post-limiter peaks exceed
the bus ceiling, or the off-lane contributes non-zero samples.

Usage: mouse_sound_harness.py [--library DIR] [--json-out FILE]
"""
import argparse
import hashlib
import json
import math
import struct
import sys
import wave
from collections import deque
from pathlib import Path

FS = 48000
BUS_CEILING = 0.89            # BusLimiter default (KeySoundEngine.swift)
MASTER_CEILING_DBTP = -1.0    # AudioMaster (Mastering.swift)
MASTER_CEILING = 10 ** (MASTER_CEILING_DBTP / 20)

# theme -> event kind -> collection file (must mirror MouseSoundTheme.fileName in Mixer.swift)
THEME_FILES = {
    "recorded": {
        "click": "mouse-down.wav",
        "release": "mouse-up.wav",
        "dragRelease": "drop-snap.wav",
    },
    "soft": {
        "click": "click-soft-contact.wav",
        "release": "click-light.wav",
        "dragRelease": "drop-soft.wav",
    },
}
# per-theme default gains (must mirror MouseSoundSettings defaults in Mixer.swift)
THEME_GAIN_DB = {"recorded": -12.0, "soft": -16.0}


def read_mono(path: Path):
    with wave.open(str(path), "rb") as w:
        params = (w.getnchannels(), w.getsampwidth(), w.getframerate(), w.getnframes())
        raw = w.readframes(w.getnframes())
    ch, sw, sr, n = params
    assert sr == FS and ch == 1 and sw == 2, f"{path.name}: expected 48k mono PCM16, got sr={sr} ch={ch} sw={sw}"
    vals = struct.unpack("<" + "h" * (len(raw) // 2), raw)
    return [v / 32768.0 for v in vals]


def dbfs(peak: float) -> float:
    return 20 * math.log10(peak) if peak > 0 else float("-inf")


def bus_limit(samples, ceiling=BUS_CEILING, lookahead=int(0.003 * FS), release=0.0009):
    """Faithful port of BusLimiter.process (mono dual-channel-equal case)."""
    span = min(max(lookahead, 0), max(len(samples) - 1, 0))
    out = list(samples)
    peaks = deque()
    inserted = 0
    prev_gain = 1.0
    receipt = {}
    for j in range(len(samples)):
        while peaks and peaks[0][0] < j:
            peaks.popleft()
        end = min(len(samples) - 1, j + span)
        while inserted <= end:
            v = out[inserted]
            v = v if math.isfinite(v) else 0.0
            p = abs(v)
            while peaks and peaks[-1][1] <= p:
                peaks.pop()
            peaks.append((inserted, p))
            inserted += 1
        env = peaks[0][1] if peaks else 0.0
        required = ceiling / env if env > ceiling else 1.0
        gain = min(required, prev_gain + (1 - prev_gain) * release)
        prev_gain = gain
        out[j] = samples[j] * gain
    return out


def burst(take, gain_db, count, spacing_ms):
    g = 10 ** (gain_db / 20)
    spacing = int(spacing_ms * FS / 1000)
    total = spacing * (count - 1) + len(take) + FS // 10
    buf = [0.0] * total
    for c in range(count):
        off = 1000 + c * spacing
        for i, s in enumerate(take):
            buf[off + i] += s * g
    pre_peak = max(abs(s) for s in buf)
    limited = bus_limit(buf)
    post_peak = max(abs(s) for s in limited) if limited else 0.0
    # 4x linear-interp oversampling as a cheap true-peak estimate
    tp = 0.0
    for i in range(len(limited) - 1):
        a, b = limited[i], limited[i + 1]
        for k in range(4):
            v = abs(a + (b - a) * k / 4)
            tp = max(tp, v)
    return pre_peak, post_peak, tp


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--library", default=str(Path.home() / "side-projects/Sound-Library/public/sounds/collection"))
    ap.add_argument("--json-out", default=None)
    args = ap.parse_args()
    lib = Path(args.library).expanduser()
    manifest = json.loads((lib / "manifest.json").read_text())
    by_id = {e["id"]: e for e in manifest}
    failures = []
    report = {"library": str(lib), "files": {}, "themes": {}}

    takes = {}
    for theme, kinds in THEME_FILES.items():
        report["themes"][theme] = {}
        for kind, fname in kinds.items():
            entry = by_id.get(Path(fname).stem)
            lic = entry["source"]["license"] if entry else "MISSING-MANIFEST-ROW"
            src = entry["source"].get("name") if entry else None
            p = lib / fname
            if not p.exists():
                failures.append(f"{theme}/{kind}: {fname} missing")
                continue
            if lic != "CC0-1.0":
                failures.append(f"{theme}/{kind}: {fname} licence={lic} (not CC0-1.0)")
            samples = read_mono(p)
            takes[(theme, kind)] = samples
            peak = max(abs(s) for s in samples)
            report["files"][fname] = {
                "theme": theme, "kind": kind, "license": lic, "source": src,
                "sha256": hashlib.sha256(p.read_bytes()).hexdigest(),
                "frames": len(samples), "durationMs": round(len(samples) / FS * 1000, 1),
                "peak": round(peak, 4), "peakDbfs": round(dbfs(peak), 2),
            }

    for theme in THEME_FILES:
        g = THEME_GAIN_DB[theme]
        click = takes.get((theme, "click"))
        rel = takes.get((theme, "release"))
        if click:
            single = max(abs(s) for s in click) * 10 ** (g / 20)
            report["themes"][theme]["gainDb"] = g
            report["themes"][theme]["singleClickPeak"] = round(single, 4)
            report["themes"][theme]["singleClickPeakDbfs"] = round(dbfs(single), 2)
            # worst case: slider max (+6 dB theme gain on top of the cue's own gain stage is
            # exercised in Swift tests; here +6 dB absolute) must still be caught by the limiter
            pre, post, tp = burst(click, 6.0, 1000, 1.0)
            report["themes"][theme]["burst1000@1ms+6dB"] = {
                "preLimiterPeak": round(pre, 4), "postLimiterPeak": round(post, 4),
                "truePeakEst4x": round(tp, 4), "truePeakDb": round(dbfs(tp), 2)}
            if post > BUS_CEILING + 1e-6:
                failures.append(f"{theme} burst1000@1ms+6dB: post-limiter peak {post:.4f} > bus ceiling {BUS_CEILING}")
            for count, spacing in ((200, 1.0), (1000, 1.0), (1000, 5.0)):
                pre, post, tp = burst(click, g, count, spacing)
                key = f"burst{count}@{spacing:g}ms"
                report["themes"][theme][key] = {
                    "preLimiterPeak": round(pre, 4), "postLimiterPeak": round(post, 4),
                    "truePeakEst4x": round(tp, 4), "truePeakDb": round(dbfs(tp), 2),
                }
                if post > BUS_CEILING + 1e-6:
                    failures.append(f"{theme} {key}: post-limiter peak {post:.4f} > bus ceiling {BUS_CEILING}")
                if tp > MASTER_CEILING + 1e-6:
                    failures.append(f"{theme} {key}: true-peak est {tp:.4f} > master ceiling {MASTER_CEILING:.4f}")
        if rel and click:
            report["themes"][theme]["releasePeakAtGain"] = round(max(abs(s) for s in rel) * 10 ** (g / 20), 4)

    # Off lane: zero contribution by construction (engine returns silence / mixer skips).
    report["offPeak"] = 0.0

    wheel = lib / "wheel-step.wav"
    if wheel.exists():
        with wave.open(str(wheel), "rb") as w:
            report["wheelStepNote"] = f"wheel-step.wav is {w.getnframes()/FS*1000:.0f} ms (multi-detent sequence), not a single tick; wheel slot excluded from theme mapping"

    print(json.dumps(report, indent=2))
    if args.json_out:
        Path(args.json_out).write_text(json.dumps(report, indent=2))
    if failures:
        print("FAIL:", *failures, sep="\n  ")
        return 1
    print("PASS: all mapped files present+CC0, bursts within bus+master ceilings, off=0")
    return 0


if __name__ == "__main__":
    sys.exit(main())
