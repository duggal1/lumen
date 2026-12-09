# Export harness (A13)

Build-free experiments for export/GIF honesty. No Swift build is needed to
run these; they mirror the maths in `Sources/LumenExport/GIFPalette.swift`.

## gif_palette_experiment.py

Synthetic gradient+text frames (320×180, 24 frames, generated in-script —
no fixtures, no downloads) comparing:

- **global two-pass palette** — 15-bit histogram over the whole animation,
  one weighted-median-cut palette (≤256 colours), nearest-colour mapping
  via 15-bit bins. This is the Lumen exporter algorithm.
- **per-frame single-pass palettes** — the previous behaviour (each frame
  quantized independently).
- optionally, a real **FFmpeg two-pass reference**
  (`palettegen=max_colors=256:stats_mode=full` + `paletteuse=dither=none`)
  on the same PNG sequence.

```sh
python3 Tools/export-harness/gif_palette_experiment.py            # maths only
python3 Tools/export-harness/gif_palette_experiment.py --ffmpeg   # + reference encode
python3 Tools/export-harness/gif_palette_experiment.py --out Tools/export-harness/results.json
```

Requires numpy + Pillow (present on the dev machine); FFmpeg only for
`--ffmpeg`. Runtime is ~1–2 min (per-frame median cuts in Python).

Measured on this machine (see `results.json`, synthetic — not a quality
gate for real footage):

| path | MSE | PSNR | static-pixel pumping | bytes (Pillow re-encode) |
|---|---:|---:|---:|---:|
| global two-pass (Lumen) | 52.7 | 30.9 dB | **0.0%** | 238,727 |
| per-frame single-pass (old) | 16.8 | 35.9 dB | **59.2%** of static pixels change mapped colour per step | 280,791 |
| FFmpeg two-pass reference | 45.4 | 31.6 dB | 0.0% | 212,354 (real GIF) |

Read: a global palette trades ~5 dB of per-frame PSNR for zero temporal
palette pumping and a smaller file, at quality comparable to FFmpeg's
palettegen. Gates in the script encode exactly that tradeoff
(pumping < 0.1%, MSE ≤ 4× per-frame, global PSNR ≥ 28 dB) and exit
non-zero if violated.
