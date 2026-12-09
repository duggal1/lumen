#!/usr/bin/env python3
"""GIF palette experiment for Lumen export honesty (Track A13).

Clean-room reimplementation of the *concept* in Recordly's GIF optimisation
(two-pass palette generation: analyse the whole animation first, then map
frames onto one shared palette) — no Recordly code is copied or invoked.
Lumen ships no FFmpeg binary, so the Swift exporter implements this
natively (Sources/LumenExport/GIFPalette.swift); this harness mirrors the
same maths in Python over synthetic gradient+text frames and measures:

  * global two-pass palette (15-bit histogram + weighted median cut,
    one shared palette, nearest-colour mapping with a 30/59/11 weighted
    distance) — the Lumen algorithm;
  * per-frame palettes (the old single-pass behaviour: every frame gets
    its own independently derived palette).

Metrics: MSE / PSNR / mean-abs error, static-pixel palette *pumping*
(pixels whose source colour did not change but mapped colour did between
consecutive frames — visible flicker), palette sizes, and indicative GIF
bytes via a Pillow re-encode of the mapped frames. With --ffmpeg it also
runs a real two-pass palettegen/paletteuse encode of the same PNG
sequence (max_colors=256) as an external reference point.

Usage:
  python3 gif_palette_experiment.py [--ffmpeg] [--out results.json]
Exit code is non-zero if the honesty gates fail.
"""

import argparse
import io
import json
import math
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

import numpy as np
from PIL import Image

W, H, FRAMES = 320, 180, 24
MAX_COLORS = 256

# Tiny 3x5 glyphs so "text" is real sharp-edged structure, not noise.
FONT = {
    "L": ["100", "100", "100", "100", "111"],
    "U": ["101", "101", "101", "101", "111"],
    "M": ["101", "111", "111", "101", "101"],
    "E": ["111", "100", "110", "100", "111"],
    "N": ["101", "111", "111", "111", "101"],
    "G": ["111", "100", "101", "101", "111"],
    "I": ["111", "010", "010", "010", "111"],
    "F": ["111", "100", "110", "100", "100"],
    "2": ["110", "001", "010", "100", "111"],
    "5": ["111", "100", "110", "001", "111"],
    "6": ["111", "100", "111", "101", "111"],
    "0": ["111", "101", "101", "101", "111"],
    " ": ["000"] * 5,
}


def synthetic_frames() -> np.ndarray:
    """Gradient field (hue drifting per frame) + sharp text + moving cursor block."""
    frames = np.zeros((FRAMES, H, W, 3), dtype=np.uint8)
    xs = np.arange(W)[None, :]
    ys = np.arange(H)[:, None]
    for f in range(FRAMES):
        r = np.clip(xs * 255 // W + f * 2, 0, 255)
        g = np.clip(ys * 255 // H + f, 0, 255)
        b = np.clip((xs + ys) * 255 // (W + H) + f * 3, 0, 255)
        frame = np.stack([np.broadcast_to(r, (H, W)), np.broadcast_to(g, (H, W)),
                          np.broadcast_to(b, (H, W))], axis=-1).astype(np.uint8)
        # Two text lines, one dark-on-light, one light-on-dark.
        for line, (text, dy, colour) in enumerate(
                [("LUMEN GIF", 24, (12, 12, 12)), ("GIF 256", 120, (250, 248, 235))]):
            for ci, ch in enumerate(text):
                glyph = FONT[ch]
                for gy, row in enumerate(glyph):
                    for gx, bit in enumerate(row):
                        if bit == "1":
                            y0, x0 = dy + gy * 4, 16 + ci * 22 + gx * 4
                            frame[y0:y0 + 4, x0:x0 + 4] = colour
        # Moving cursor-like block.
        cx, cy = 30 + f * 9, 60 + (f % 5) * 14
        frame[cy:cy + 12, cx:cx + 12] = (255, 255, 255)
        frame[cy:cy + 12, cx:cx + 2] = (0, 0, 0)
        frames[f] = frame
    return frames


def expand5(v: np.ndarray) -> np.ndarray:
    return (v << 3) | (v >> 2)


def median_cut(entries_rgb: np.ndarray, counts: np.ndarray, max_colors: int) -> np.ndarray:
    """Weighted median cut, deterministic tie-breaking (widest range, then
    largest population, then lowest box index; R>G>B channels). Mirrors
    GIFPaletteBuilder.palette() in Swift (channel values are the entry
    values — 5-bit-expanded bin centres for the global path). NumPy
    lexsort keeps this fast enough to run per frame in the harness."""
    counts = counts.astype(np.int64)
    boxes: list[np.ndarray] = [np.arange(len(counts))]

    def box_stats(box: np.ndarray):
        vals = entries_rgb[box]
        return vals.max(axis=0) - vals.min(axis=0), int(counts[box].sum())

    # Cache per-box stats; only the two children of a split are recomputed.
    stats = [box_stats(boxes[0])]
    while len(boxes) < max_colors:
        best_i, best_range, best_total = -1, -1, 0
        for i, box in enumerate(boxes):
            if len(box) <= 1:
                continue
            rng, total = stats[i]
            widest = int(rng.max())
            if widest > best_range or (widest == best_range and total > best_total):
                best_i, best_range, best_total = i, widest, total
        if best_i < 0 or best_range == 0:
            break
        box = boxes[best_i]
        rng = stats[best_i][0]
        channel = int(np.argmax(rng))  # first max: R, then G, then B
        vals = entries_rgb[box]
        # Sort by (split channel, R, G, B, original index) — total order.
        order = box[np.lexsort((box, vals[:, 2], vals[:, 1], vals[:, 0], vals[:, channel]))]
        cumulative = np.cumsum(counts[order])
        pos = int(np.searchsorted(cumulative, best_total // 2))  # first cum >= total/2, as in Swift
        split = min(max(pos + 1, 1), len(order) - 1)
        left, right = order[:split], order[split:]
        boxes[best_i] = left
        stats[best_i] = box_stats(left)
        boxes.insert(best_i + 1, right)
        stats.insert(best_i + 1, box_stats(right))

    palette = []
    for box in boxes:
        total = counts[box].astype(np.float64)
        palette.append((entries_rgb[box].astype(np.float64) * total[:, None]).sum(axis=0) / total.sum())
    return np.clip(np.round(palette), 0, 255).astype(np.uint8)


def global_palette(frames: np.ndarray) -> np.ndarray:
    """15-bit histogram over every frame (mirrors the Swift builder)."""
    bins = (frames >> 3).astype(np.int32)
    keys = (bins[..., 0] << 10) | (bins[..., 1] << 5) | bins[..., 2]
    uniq, counts = np.unique(keys, return_counts=True)
    rgb5 = np.stack([(uniq >> 10) & 31, (uniq >> 5) & 31, uniq & 31], axis=1)
    return median_cut(expand5(rgb5).astype(np.uint8), counts, MAX_COLORS)


def map_exact_colours(frame: np.ndarray, palette: np.ndarray) -> np.ndarray:
    flat = frame.reshape(-1, 3)
    uniq, inverse = np.unique(flat, axis=0, return_inverse=True)
    mapped = np.empty_like(uniq)
    pal = palette.astype(np.int32)
    weights = np.array([30, 59, 11], dtype=np.int32)
    for start in range(0, len(uniq), 2048):
        chunk = uniq[start:start + 2048].astype(np.int32)
        diff = chunk[:, None, :] - pal[None, :, :]
        dist = (diff * diff * weights).sum(axis=2)
        mapped[start:start + len(chunk)] = palette[np.argmin(dist, axis=1)]
    return mapped[inverse].reshape(frame.shape)


def map_via_bins(frame: np.ndarray, palette: np.ndarray) -> np.ndarray:
    """Map through 15-bit bins (Swift mapper cache semantics): the bin
    centre is the query colour, so mapping is a pure function of bin."""
    bins = (frame >> 3).astype(np.int32)
    keys = (bins[..., 0] << 10) | (bins[..., 1] << 5) | bins[..., 2]
    uniq = np.unique(keys)
    centres = expand5(np.stack([(uniq >> 10) & 31, (uniq >> 5) & 31, uniq & 31], axis=1)).astype(np.int32)
    pal = palette.astype(np.int32)
    weights = np.array([30, 59, 11], dtype=np.int32)
    mapped_uniq = np.empty_like(centres)
    for start in range(0, len(uniq), 2048):
        chunk = centres[start:start + 2048]
        diff = chunk[:, None, :] - pal[None, :, :]
        dist = (diff * diff * weights).sum(axis=2)
        mapped_uniq[start:start + len(chunk)] = palette[np.argmin(dist, axis=1)]
    lookup = {int(k): mapped_uniq[i] for i, k in enumerate(uniq)}
    lut = np.zeros((32768, 3), dtype=np.uint8)
    for k, v in lookup.items():
        lut[k] = v
    return lut[keys.reshape(-1)].reshape(frame.shape)


def metrics(source: np.ndarray, mapped: np.ndarray) -> dict:
    diff = source.astype(np.float64) - mapped.astype(np.float64)
    mse_per_frame = (diff * diff).mean(axis=(1, 2, 3))
    mae = np.abs(diff).mean()
    pumping = 0.0
    pumped_pixels = 0
    for f in range(1, len(source)):
        static = np.all(source[f] == source[f - 1], axis=2)
        changed = np.any(mapped[f] != mapped[f - 1], axis=2)
        pumped_pixels += int((static & changed).sum())
        pumping = max(pumping, float((static & changed).sum()) / max(int(static.sum()), 1))
    mse = float(mse_per_frame.mean())
    return {
        "mse": round(mse, 3),
        "psnrDb": round(10 * math.log10(255 * 255 / mse), 2) if mse > 0 else None,
        "worstFrameMse": round(float(mse_per_frame.max()), 3),
        "meanAbsoluteError": round(float(mae), 3),
        "maxStaticPumpingFraction": round(pumping, 6),
        "pumpedStaticPixelsTotal": pumped_pixels,
    }


def pillow_gif_bytes(mapped: np.ndarray) -> int:
    images = [Image.fromarray(frame) for frame in mapped]
    buf = io.BytesIO()
    images[0].save(buf, format="GIF", save_all=True, append_images=images[1:],
                   duration=67, loop=0)
    return len(buf.getvalue())


def ffmpeg_reference(frames: np.ndarray) -> dict | None:
    ffmpeg = shutil.which("ffmpeg")
    if not ffmpeg:
        return {"available": False}
    with tempfile.TemporaryDirectory(prefix="a13-ffmpeg-") as td:
        tmp = Path(td)
        for i, frame in enumerate(frames):
            Image.fromarray(frame).save(tmp / f"f{i:03d}.png")
        palette = tmp / "palette.png"
        out = tmp / "out.gif"
        base = [ffmpeg, "-hide_banner", "-loglevel", "error", "-nostdin", "-y"]
        r1 = subprocess.run(base + ["-framerate", "15", "-i", str(tmp / "f%03d.png"),
                                    "-vf", "palettegen=max_colors=256:stats_mode=full",
                                    "-frames:v", "1", str(palette)],
                            capture_output=True, text=True)
        if r1.returncode != 0:
            return {"available": True, "error": r1.stderr[-500:]}
        r2 = subprocess.run(base + ["-framerate", "15", "-i", str(tmp / "f%03d.png"),
                                    "-i", str(palette),
                                    "-filter_complex", "[0:v][1:v]paletteuse=dither=none[out]",
                                    "-map", "[out]", str(out)],
                            capture_output=True, text=True)
        if r2.returncode != 0:
            return {"available": True, "error": r2.stderr[-500:]}
        gif = Image.open(out)
        decoded = []
        try:
            while True:
                decoded.append(np.asarray(gif.convert("RGB")).copy())
                gif.seek(gif.tell() + 1)
        except EOFError:
            pass
        n = min(len(decoded), len(frames))
        dec = np.stack(decoded[:n])
        m = metrics(frames[:n], dec)
        m.update({"available": True, "bytes": out.stat().st_size, "frames": n})
        return m


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--ffmpeg", action="store_true", help="also run a real palettegen/paletteuse reference encode")
    ap.add_argument("--out", default=None, help="write results JSON here")
    args = ap.parse_args()

    frames = synthetic_frames()

    # Global two-pass (Lumen algorithm).
    gpal = global_palette(frames)
    global_mapped = np.stack([map_via_bins(f, gpal) for f in frames])

    # Per-frame single-pass (old behaviour).
    per_frame_mapped = []
    per_frame_palettes = []
    for f in frames:
        flat = f.reshape(-1, 3)
        uniq, counts = np.unique(flat, axis=0, return_counts=True)
        pal = median_cut(uniq, counts, MAX_COLORS)
        per_frame_palettes.append(pal)
        per_frame_mapped.append(map_exact_colours(f, pal))
    per_frame_mapped = np.stack(per_frame_mapped)

    result = {
        "label": "SYNTHETIC gradient+text frames; Python mirror of Lumen GIFPalette maths",
        "frames": FRAMES, "width": W, "height": H, "maxColors": MAX_COLORS,
        "globalTwoPass": {**metrics(frames, global_mapped),
                          "paletteColors": int(len(gpal)),
                          "pillowGifBytes": pillow_gif_bytes(global_mapped)},
        "perFrameSinglePass": {**metrics(frames, per_frame_mapped),
                               "paletteColors": [int(len(p)) for p in per_frame_palettes],
                               "pillowGifBytes": pillow_gif_bytes(per_frame_mapped)},
    }
    if args.ffmpeg:
        result["ffmpegTwoPassReference"] = ffmpeg_reference(frames)

    g, p = result["globalTwoPass"], result["perFrameSinglePass"]
    # The global palette deliberately trades per-frame PSNR for temporal
    # stability (zero pumping) and smaller files. Gates encode that
    # evidenced tradeoff, not per-frame optimality: absolute PSNR floor so
    # the shared palette is still faithful, bounded MSE ratio vs per-frame.
    gates = {
        "globalPumpingBelow0.1Percent": g["maxStaticPumpingFraction"] < 0.001,
        "globalMseWithin4xPerFrame": g["mse"] <= p["mse"] * 4 + 1,
        "globalPsnrAtLeast28dB": (g["psnrDb"] or 0) >= 28,
    }
    result["gates"] = gates
    text = json.dumps(result, indent=2)
    print(text)
    if args.out:
        Path(args.out).write_text(text + "\n")
    if not all(gates.values()):
        print("GATES FAILED: %s" % gates, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
