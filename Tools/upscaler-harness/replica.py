"""Numpy transliteration of Lumen's Metal upscaler chain.

THIS IS A PYTHON REPLICA, NOT A METAL MEASUREMENT. It follows
Sources/LumenRender/Shaders/Upscale.metal kernel-by-kernel
(up_directed anisotropic Lanczos2 with the Nyquist-crisp path,
up_shock, up_sharpen) and Upscaler.swift's stage decomposition and
effective (clamped) params, so it can rank *algorithm shapes* against
baselines before a GPU slot exists. Numbers labelled "replica" in
results.json must never be quoted as Metal kernel results; the Metal
chain is measured only by the Swift test slot (UpscalerEliteTests /
UpscalerSharpness*Tests).

Fidelity choices, documented honestly:
- Intermediate results are clipped to [0,1] and rounded to the 8-bit
  grid after every kernel, matching the rgba8Unorm intermediate
  textures the Metal chain ping-pongs through (Upscaler.buffer).
- Texture reads replicate the shader's edge clamping.
"""
import numpy as np

LUMA = np.array([0.2126, 0.7152, 0.0722], dtype=np.float64)

# Mirror of Upscaler.stages() in Upscaler.swift.
STAGES = {2: [2], 3: [3], 4: [2, 2], 5: [5], 6: [2, 3], 8: [2, 2, 2], 10: [2, 5]}

# Mirror of Upscaler.effectiveParams() clamps for the shipped defaults.
DEFAULTS = dict(edge_sharpness=0.85, shock=0.7, shock_iterations=2, final_sharpen=0.6)


def _smoothstep(a, b, x):
    t = np.clip((x - a) / (b - a), 0.0, 1.0)
    return t * t * (3.0 - 2.0 * t)


def _lanczos2(r):
    out = np.zeros_like(r)
    small = r < 1e-4
    mid = (~small) & (r < 2.0)
    out[small] = 1.0
    x = np.pi * r[mid]
    out[mid] = (np.sin(x) / x) * (np.sin(0.5 * x) / (0.5 * x))
    return out


def _store(x):
    """rgba8Unorm texture store: clamp + 8-bit rounding."""
    return np.round(np.clip(x, 0.0, 1.0) * 255.0) / 255.0


def _gather(padded, ix, iy):
    """padded[y, x] gather for index arrays ix, iy of equal shape."""
    return padded[iy, ix]


def directed(src, scale, sharp):
    h, w, _ = src.shape
    oh, ow = h * scale, w * scale
    yy, xx = np.mgrid[0:oh, 0:ow].astype(np.float64)
    ux = (xx + 0.5) / scale - 0.5
    uy = (yy + 0.5) / scale - 0.5
    i0x = np.floor(ux).astype(np.int64)
    i0y = np.floor(uy).astype(np.int64)
    fx = ux - i0x
    fy = uy - i0y

    padded = np.pad(src, ((2, 2), (2, 2), (0, 0)), mode="edge")
    # Tissue: patch[j][i] at source coords (i0x + i-1, i0y + j-1).
    patch = [[None] * 4 for _ in range(4)]
    lum = [[None] * 4 for _ in range(4)]
    for j in range(4):
        for i in range(4):
            ix = np.clip(i0x + (i - 1), 0, w - 1) + 2
            iy = np.clip(i0y + (j - 1), 0, h - 1) + 2
            patch[j][i] = _gather(padded, ix, iy)
            lum[j][i] = patch[j][i] @ LUMA

    jxx = np.zeros((oh, ow))
    jxy = np.zeros((oh, ow))
    jyy = np.zeros((oh, ow))
    for j in (1, 2):
        for i in (1, 2):
            gx = 0.5 * (lum[j][i + 1] - lum[j][i - 1])
            gy = 0.5 * (lum[j + 1][i] - lum[j - 1][i])
            wgt = ((fx if i == 2 else 1.0 - fx)
                   * (fy if j == 2 else 1.0 - fy))
            jxx += wgt * gx * gx
            jxy += wgt * gx * gy
            jyy += wgt * gy * gy
    ang = 0.5 * np.arctan2(2.0 * jxy, jxx - jyy)
    nx, ny = np.cos(ang), np.sin(ang)
    tx, ty = -ny, nx
    tr = jxx + jyy
    mag = np.sqrt(np.maximum(tr, 0.0))
    coh = np.sqrt(np.maximum((jxx - jyy) ** 2 + 4.0 * jxy ** 2, 0.0)) / (tr + 1e-6)
    anis = coh * _smoothstep(0.02, 0.12, mag)

    mean = 0.25 * (lum[1][1] + lum[1][2] + lum[2][1] + lum[2][2])
    alternations = np.zeros((oh, ow))
    for j in (1, 2):
        s = (lum[j][1] - mean) * (lum[j][2] - mean)
        alternations += 1.0 - _smoothstep(-0.05, 0.0, s)
    for i in (1, 2):
        s = (lum[1][i] - mean) * (lum[2][i] - mean)
        alternations += 1.0 - _smoothstep(-0.05, 0.0, s)
    anis *= 1.0 - 0.95 * _smoothstep(1.0, 2.0, alternations)
    s_across = 1.0 + anis * sharp * 0.7
    s_along = 1.0 - anis * 0.45

    acc = np.zeros((oh, ow, 3))
    wsum = np.zeros((oh, ow))
    mn = np.full((oh, ow, 3), 1.0)
    mx = np.zeros((oh, ow, 3))
    for j in range(4):
        for i in range(4):
            d_x = float(i - 1) - fx
            d_y = float(j - 1) - fy
            along_n = d_x * nx + d_y * ny
            along_t = d_x * tx + d_y * ty
            r = np.sqrt((along_n * s_across) ** 2 + (along_t * s_along) ** 2)
            wgt = _lanczos2(r)
            acc += wgt[:, :, None] * patch[j][i]
            wsum += wgt
            mn = np.minimum(mn, patch[j][i])
            mx = np.maximum(mx, patch[j][i])

    res = acc / np.where(np.abs(wsum) > 1e-4, wsum, 1.0)[:, :, None]
    hf = _smoothstep(1.0, 2.0, alternations)
    sx = _smoothstep(0.35, 0.65, fx)
    sy = _smoothstep(0.35, 0.65, fy)
    crisp = ((patch[1][1] * (1 - sx)[:, :, None] + patch[1][2] * sx[:, :, None]) * (1 - sy)[:, :, None]
             + (patch[2][1] * (1 - sx)[:, :, None] + patch[2][2] * sx[:, :, None]) * sy[:, :, None])
    res = np.clip(res, -1e6, 1e6)
    bad = ~np.isfinite(res).all(axis=2)
    if bad.any():
        res[bad] = crisp[bad]
    res = res * (1 - hf)[:, :, None] + crisp * hf[:, :, None]
    slack = (mx - mn) * 0.02
    return _store(np.minimum(np.maximum(res, mn - slack), mx + slack))


def shock(src, strength, edge_lo, edge_hi, k=30.0):
    h, w, _ = src.shape
    padded = np.pad(src, ((1, 1), (1, 1), (0, 0)), mode="edge")
    c = [[None] * 3 for _ in range(3)]
    lum = [[None] * 3 for _ in range(3)]
    for j in range(3):
        for i in range(3):
            c[j][i] = padded[j:j + h, i:i + w, :]
            lum[j][i] = c[j][i] @ LUMA
    gx = 0.5 * (lum[1][2] - lum[1][0])
    gy = 0.5 * (lum[2][1] - lum[0][1])
    mag = np.sqrt(gx * gx + gy * gy)
    ixx = lum[1][2] - 2.0 * lum[1][1] + lum[1][0]
    iyy = lum[2][1] - 2.0 * lum[1][1] + lum[0][1]
    ixy = 0.25 * (lum[2][2] - lum[2][0] - lum[0][2] + lum[0][0])
    inn = (gx * gx * ixx + 2.0 * gx * gy * ixy + gy * gy * iyy) / (mag * mag + 1e-8)
    s = -np.tanh(inn * k)
    wgt = strength * _smoothstep(edge_lo, edge_hi, mag) * np.abs(s)

    stack = np.stack([c[j][i] for j in range(3) for i in range(3)], axis=0)  # (9,H,W,3)
    lstack = np.stack([lum[j][i] for j in range(3) for i in range(3)], axis=0)
    hi_idx = np.argmax(lstack, axis=0)
    lo_idx = np.argmin(lstack, axis=0)
    hi = np.take_along_axis(stack, hi_idx[None, :, :, None], axis=0)[0]
    lo = np.take_along_axis(stack, lo_idx[None, :, :, None], axis=0)[0]
    target = np.where((s > 0)[:, :, None], hi, lo)
    centre = c[1][1]
    return _store(centre * (1 - wgt)[:, :, None] + target * wgt[:, :, None])


def sharpen(src, amount):
    h, w, _ = src.shape
    padded = np.pad(src, ((1, 1), (1, 1), (0, 0)), mode="edge")
    kernel = np.array([[1, 2, 1], [2, 4, 2], [1, 2, 1]], dtype=np.float64) / 16.0
    blur = np.zeros_like(src)
    mn = np.full_like(src, 1.0)
    mx = np.zeros_like(src)
    for j in range(3):
        for i in range(3):
            tap = padded[j:j + h, i:i + w, :]
            blur += kernel[j, i] * tap
            mn = np.minimum(mn, tap)
            mx = np.maximum(mx, tap)
    centre = src
    rng = np.max(mx - mn, axis=2)
    adapt = 1.0 - 0.5 * _smoothstep(0.45, 0.95, rng)
    o = centre + amount * adapt[:, :, None] * 2.0 * (centre - blur)
    slack = (mx - mn) * 0.03
    return _store(np.minimum(np.maximum(o, mn - slack), mx + slack))


def upscale_replica(src, factor, edge_sharpness=0.85, shock_strength=0.7,
                    shock_iterations=4, final_sharpen=0.6):
    """Full Lumen chain replica for an integer ladder factor.

    Params are clamped exactly as Upscaler.effectiveParams does, so the
    replica ranks the algorithm that ships, not the raw model fields.
    """
    edge_sharpness = min(max(edge_sharpness, 0.0), 2.0) if np.isfinite(edge_sharpness) else 0.0
    shock_strength = min(max(shock_strength, 0.0), 1.0) if np.isfinite(shock_strength) else 0.0
    shock_iterations = min(max(int(shock_iterations), 0), 2)
    final_sharpen = min(max(final_sharpen, 0.0), 2.0) if np.isfinite(final_sharpen) else 0.0

    img = src.astype(np.float64)
    stages = STAGES.get(factor, [max(factor, 2)])
    cum = 1.0
    for s in stages:
        img = directed(img, s, edge_sharpness)
        cum *= float(s)
        for _ in range(shock_iterations):
            img = shock(img, shock_strength, 0.04 / cum, 0.25 / cum)
    if final_sharpen > 0:
        img = sharpen(img, final_sharpen)
    return img
