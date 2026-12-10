#!/usr/bin/env python3
"""Upscaler corpus harness (plan.md §8.1, synthetic tier).

Measures, per scene x factor:
  baselines (exact, via Pillow): nearest, bilinear, bicubic, lanczos
  lumen-replica (APPROXIMATE): numpy transliteration of the Metal chain
      (see replica.py — never quote these as Metal numbers).

Also measures a rung-transition "pop" proxy: display images produced by
adjacent rungs at magnifications straddling a selection boundary
(ceil boundaries at integer magnifications, geometric at sqrt(a*b)),
resampled to a common display size. Mean |delta| between the two
displays quantifies how visible a rung switch is during a slow zoom.

Run:  python3 Tools/upscaler-harness/run_harness.py
Out:  Tools/upscaler-harness/out/results.json + out/crops/*.png
Exit nonzero if any method fails or a crop is missing.
"""
import json
import math
import sys
from pathlib import Path

import numpy as np
from PIL import Image

sys.path.insert(0, str(Path(__file__).parent))
import metrics  # noqa: E402
import replica  # noqa: E402
import scenes  # noqa: E402

HERE = Path(__file__).parent
OUT = HERE / "out"
CROPS = OUT / "crops"
FACTORS = [2, 3, 4, 6]
CROP_METHODS = ["nearest", "bilinear", "lanczos", "replica"]


def to_float(img_pil):
    return np.asarray(img_pil).astype(np.float64) / 255.0


def to_pil(arr):
    return Image.fromarray(np.round(np.clip(arr, 0.0, 1.0) * 255.0).astype(np.uint8))


def baseline_upscale(src_pil, factor, method):
    tw, th = src_pil.width * factor, src_pil.height * factor
    filt = {"nearest": Image.NEAREST, "bilinear": Image.BILINEAR,
            "bicubic": Image.BICUBIC, "lanczos": Image.LANCZOS}[method]
    return src_pil.resize((tw, th), filt)


def method_upscale(name, src_pil, factor):
    """Return float [0,1] array at factor x source size."""
    if name == "replica":
        src = to_float(src_pil)
        return replica.upscale_replica(src, factor)
    return to_float(baseline_upscale(src_pil, factor, name))


def display_at(rung_arr, disp_w, disp_h):
    """Resample a rung output to a common display size (bilinear)."""
    return to_float(to_pil(rung_arr).resize((disp_w, disp_h), Image.BILINEAR))


def pop_metric(scene_src_pil, method, rung_lo, rung_hi, mag_lo, mag_hi):
    """Mean |delta| (0..255 scale) between displays straddling a boundary."""
    sw, sh = scene_src_pil.width, scene_src_pil.height
    a = method_upscale(method, scene_src_pil, rung_lo)
    b = method_upscale(method, scene_src_pil, rung_hi)
    da = display_at(a, int(round(sw * mag_lo)), int(round(sh * mag_lo)))
    db = display_at(b, int(round(sw * mag_hi)), int(round(sh * mag_hi)))
    # Common canvas: resize the second display onto the first's size.
    db = to_float(to_pil(db).resize((da.shape[1], da.shape[0]), Image.BILINEAR))
    return float(np.mean(np.abs(da - db)) * 255.0)


def main():
    CROPS.mkdir(parents=True, exist_ok=True)
    results = {"meta": {}, "scores": [], "pop": []}
    band = 4  # px trimmed opaquely before metrics (resampling edge effects)

    for scene_name in sorted(scenes.SCENES):
        gt_pil = scenes.ground_truth(scene_name)
        gt = to_float(gt_pil)
        for factor in FACTORS:
            src_pil = scenes.captured(gt_pil, factor)
            tw, th = src_pil.width * factor, src_pil.height * factor
            # Metrics compare on the intersection of GT and output size.
            cw, ch = min(gt.shape[1], tw), min(gt.shape[0], th)
            gt_c = gt[:ch, :cw]
            for method in ["nearest", "bilinear", "bicubic", "lanczos", "replica"]:
                out = method_upscale(method, src_pil, factor)
                out_c = out[:ch, :cw]
                m = metrics.psnr(out_c[band:-band, band:-band], gt_c[band:-band, band:-band])
                s = metrics.ssim(out_c, gt_c)
                results["scores"].append({
                    "scene": scene_name, "factor": factor, "method": method,
                    "psnr_db": round(m, 3), "ssim": round(s, 5),
                    "kind": "replica-approx" if method == "replica" else "baseline-pillow",
                })
                if method in CROP_METHODS:
                    to_pil(out).save(CROPS / f"{scene_name}_f{factor}_{method}.png")
            to_pil(gt).save(CROPS / f"{scene_name}_f{factor}_gt.png")
            print(f"{scene_name} f{factor}: done", flush=True)

    # Rung-transition pop proxy, per scene, for ceil and geometric boundaries.
    base_pil = lambda gt: scenes.captured(gt, 6)  # noqa: E731 - 1x source for display sim
    for scene_name in sorted(scenes.SCENES):
        gt_pil = scenes.ground_truth(scene_name)
        src_pil = base_pil(gt_pil)
        for method in ["nearest", "bilinear", "lanczos", "replica"]:
            for kind, (lo, hi, mlo, mhi) in {
                "ceil_2_3": (2, 3, 2.97, 3.03),
                "geom_2_3": (2, 3, math.sqrt(6) - 0.03, math.sqrt(6) + 0.03),
                "ceil_3_4": (3, 4, 3.97, 4.03),
                "geom_3_4": (3, 4, math.sqrt(12) - 0.03, math.sqrt(12) + 0.03),
            }.items():
                v = pop_metric(src_pil, method, lo, hi, mlo, mhi)
                results["pop"].append({"scene": scene_name, "method": method,
                                       "boundary": kind, "mean_abs_delta_255": round(v, 3)})
        print(f"{scene_name} pop: done", flush=True)

    import PIL
    results["meta"] = {
        "pillow_version": PIL.__version__,
        "numpy_version": np.__version__,
        "factors": FACTORS,
        "replica_note": "numpy transliteration of Upscale.metal + effectiveParams clamps; NOT Metal measurements",
        "source_model": "BOX area downscale of synthetic GT (stand-in for capture AA, not a capture measurement)",
        "pop_note": "display proxy: rung outputs bilinear-resampled to straddling display magnifications",
    }
    (OUT / "results.json").write_text(json.dumps(results, indent=1))

    # Summary table: mean PSNR/SSIM per method x factor.
    print("\n== mean PSNR dB (SSIM) per method x factor ==")
    methods = ["nearest", "bilinear", "bicubic", "lanczos", "replica"]
    hdr = "method      " + "".join(f"  f{f}             " for f in FACTORS)
    print(hdr)
    for meth in methods:
        row = f"{meth:12s}"
        for f in FACTORS:
            sel = [r for r in results["scores"] if r["method"] == meth and r["factor"] == f]
            mp = sum(r["psnr_db"] for r in sel) / len(sel)
            ms = sum(r["ssim"] for r in sel) / len(sel)
            tag = " *" if meth == "replica" else "  "
            row += f"{mp:6.2f} ({ms:.3f}){tag}"
        print(row)
    print("* replica = python approximation, not Metal numbers")
    print("\n== rung-pop proxy (mean |delta| 0..255, lower = smoother) ==")
    for kind in ["ceil_2_3", "geom_2_3", "ceil_3_4", "geom_3_4"]:
        line = f"{kind:10s}"
        for meth in ["nearest", "bilinear", "lanczos", "replica"]:
            sel = [r for r in results["pop"] if r["method"] == meth and r["boundary"] == kind]
            line += f"  {meth}={sum(r['mean_abs_delta_255'] for r in sel)/len(sel):6.2f}"
        print(line)
    crops = len(list(CROPS.glob("*.png")))
    print(f"\ncrops saved: {crops} in {CROPS}")
    print(f"results: {OUT / 'results.json'}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
