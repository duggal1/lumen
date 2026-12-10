# Upscaler harness (Track 6, plan.md §8)

Synthetic-tier corpus + metrics for Lumen's training-free upscaler.
**Honesty contract (read before quoting any number):**

- Baselines (`nearest`, `bilinear`, `bicubic`, `lanczos`) are exact
  Pillow results on the generated corpus.
- `replica` is a **numpy transliteration** of `Upscale.metal` +
  `Upscaler.effectiveParams` clamps (`replica.py`). It ranks algorithm
  shapes before a GPU slot exists. It is **not** a Metal measurement
  and must never be quoted as one. Metal numbers are earned only in
  the Swift slot (`swift test --filter upscalerElite`, plus the
  existing `UpscalerSharpness*` suites).
- The "captured source" is the ground truth **box-downscaled**
  (area average). That models a capture pipeline only loosely; real
  recordings (plan §8.1) remain a supervisor/hardware slot. Synthetic
  evidence earns no "elite" claim (§8.2 requires beating every
  baseline on SSIM *and* winning blind human crop review on real crops).

## Files

| file | role |
|---|---|
| `scenes.py` | 6 synthetic GT scenes (text, code, UI, Nyquist stripes, diagonals, gradient+edges) at 384x256 |
| `metrics.py` | PSNR + Gaussian-window SSIM (pure numpy) |
| `replica.py` | numpy replica of `up_directed`/`up_shock`/`up_sharpen` + stage decomposition |
| `run_harness.py` | scores baselines+replica at factors {2,3,4,6}, rung-pop proxy, saves crops |
| `diag.py` | stage-isolation diagnostic (which replica stage hurts) |
| `out/results.json` | machine-readable scores (regenerated) |
| `out/crops/*.png` | GT + per-method crops for human review (120 files) |

## Run

```
python3 Tools/upscaler-harness/run_harness.py   # full table + crops
python3 Tools/upscaler-harness/diag.py          # stage isolation on text
```

Requires Pillow + numpy (present on the dev Mac; no pip installs).

## Rung-pop proxy

For adjacent rungs (2→3, 3→4) straddling the ceil boundary (integer
magnification) and the geometric boundary (sqrt(a·b)), both rung
outputs are bilinear-resampled to straddling display magnifications
and compared on a common canvas. Mean |Δ| (0..255) estimates how
visible a rung switch is mid-zoom. It is a proxy for `contentFS`
sampling, not a capture of it.

## Findings from the first run (replica tier, 2026-12-09)

- Mean PSNR/SSIM: replica trailed every Pillow baseline at every
  factor (see `out/results.json`); worst on `text_block`.
- Stage isolation (`diag.py`, text f4): the **anisotropic directed
  stage** is the main fidelity liability (directed-only ≈ full-chain
  damage), shock secondary; the isotropic replica (edgeSharpness 0,
  no shock/sharpen) matched Pillow Lanczos, which validates the
  replica plumbing and isolates anisotropy as the delta.
- Rung-pop proxy: replica pops ~3× the baselines at both boundary
  types — consistent with hysteresis + mip-aware minified sampling
  being the right structural fixes (both landed in Swift/Shaders.metal
  this pass; neither depends on replica numbers).

No default tuning was changed on replica evidence alone. The Metal
side of the same question is gated by
`upscalerEliteMetalBeatsBilinearOnTextFieldGT` in the Swift slot:
if red, the anisotropic stage/shock balance is a supervisor tuning
decision armed with Metal numbers + these crops.
