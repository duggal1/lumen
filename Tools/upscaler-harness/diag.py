#!/usr/bin/env python3
"""Stage-isolation diagnostic for the replica on text_block (not a gate).

Runs the replica chain with stages toggled so a human can see which
stage mangles text-like content. Replica-only evidence; Metal behaviour
is measured by the Swift slot, never by this script.
"""
import sys
from pathlib import Path

import numpy as np
from PIL import Image

sys.path.insert(0, str(Path(__file__).parent))
import metrics  # noqa: E402
import replica  # noqa: E402
import scenes  # noqa: E402

OUT = Path(__file__).parent / "out" / "crops"


def save(name, arr):
    Image.fromarray(np.round(np.clip(arr, 0, 1) * 255).astype(np.uint8)).save(OUT / name)


def main():
    gt_pil = scenes.ground_truth("text_block")
    gt = np.asarray(gt_pil).astype(np.float64) / 255.0
    for factor in (2, 4):
        src = np.asarray(scenes.captured(gt_pil, factor)).astype(np.float64) / 255.0
        variants = {
            "directed_only": dict(shock_strength=0.0, shock_iterations=0, final_sharpen=0.0),
            "directed_shock": dict(final_sharpen=0.0),
            "directed_sharpen_only": dict(shock_strength=0.0, shock_iterations=0),
            "directed_shock15": dict(shock_strength=0.15, final_sharpen=0.0),
            "full": dict(),
            "plain_lanczosish_off": dict(edge_sharpness=0.0, shock_strength=0.0,
                                          shock_iterations=0, final_sharpen=0.0),
        }
        for name, kw in variants.items():
            out = replica.upscale_replica(src, factor, **kw)
            ch, cw = min(gt.shape[0], out.shape[0]), min(gt.shape[1], out.shape[1])
            p = metrics.psnr(out[:ch, :cw], gt[:ch, :cw])
            s = metrics.ssim(out[:ch, :cw], gt[:ch, :cw])
            print(f"f{factor} {name:26s} PSNR {p:6.2f} SSIM {s:.3f}")
            save(f"diag_textblock_f{factor}_{name}.png", out)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
