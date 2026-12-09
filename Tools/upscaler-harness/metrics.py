"""Image metrics for the upscaler corpus harness (pure numpy).

PSNR and SSIM (Gaussian-window, sigma=1.5, 11x11 support, peak=1.0 on
float arrays in [0,1]). Border pixels inside the window support are
excluded from the SSIM mean. These are the standard definitions; the
only liberty is excluding the outer 5px frame where the window would
run off the edge.
"""
import numpy as np

_RADIUS = 5
_SIGMA = 1.5
_C1 = (0.01) ** 2
_C2 = (0.03) ** 2


def _gauss_kernel():
    x = np.arange(-_RADIUS, _RADIUS + 1, dtype=np.float64)
    k = np.exp(-(x * x) / (2.0 * _SIGMA * _SIGMA))
    return k / k.sum()


def _blur(x):
    """Separable Gaussian blur of a 2D float array (edge-replicate padding)."""
    k = _gauss_kernel()
    r = _RADIUS
    xp = np.pad(x, ((0, 0), (r, r)), mode="edge")
    tmp = np.zeros_like(x)
    for i, w in enumerate(k):
        tmp += w * xp[:, i:i + x.shape[1]]
    tp = np.pad(tmp, ((r, r), (0, 0)), mode="edge")
    out = np.zeros_like(x)
    for i, w in enumerate(k):
        out += w * tp[i:i + x.shape[0], :]
    return out


def psnr(a, b):
    a = a.astype(np.float64)
    b = b.astype(np.float64)
    mse = float(np.mean((a - b) ** 2))
    if mse <= 0.0:
        return float("inf")
    return float(-10.0 * np.log10(mse))


def _ssim_channel(x, y):
    mx, my = _blur(x), _blur(y)
    vx = np.maximum(_blur(x * x) - mx * mx, 0.0)
    vy = np.maximum(_blur(y * y) - my * my, 0.0)
    cxy = _blur(x * y) - mx * my
    s = ((2.0 * mx * my + _C1) * (2.0 * cxy + _C2)
         / ((mx * mx + my * my + _C1) * (vx + vy + _C2)))
    r = _RADIUS
    core = s[r:-r, r:-r] if s.shape[0] > 2 * r and s.shape[1] > 2 * r else s
    return float(core.mean())


def ssim(a, b):
    """Mean SSIM over channels. a, b: float arrays (H,W) or (H,W,3) in [0,1]."""
    a = a.astype(np.float64)
    b = b.astype(np.float64)
    if a.ndim == 2:
        return _ssim_channel(a, b)
    return float(np.mean([_ssim_channel(a[:, :, c], b[:, :, c]) for c in range(a.shape[2])]))
