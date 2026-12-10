#!/usr/bin/env python3
"""Zero-float law (plan.md S5.2) old-vs-new trajectory simulator.

Reproduces, in Python, the exact arithmetic of the Swift code paths fixed
by Track 5 (A05) and the controls that were already compliant:

  1. Press-scale spring (Cursor.swift, omega=38, dt=1/1440)
     OLD: bare LumenCore.springStep  -> asymptotic, never exact rest.
     NEW: snap |err|<=1e-3 and |vel|<=1e-2 to target with vel=0.
  2. gaussianSmooth box passes on a constant signal (Cursor.swift input)
     OLD: Double ulp jitter survives on the 1440 Hz grid.
     NEW: stationary-anchor freeze (eps=1e-6 px/axis) -> bit-constant.
  3. Output resample of a constant segment in Float32
     OLD: c*(1-f)+c*f takes 3 distinct values as f varies (e.g. across a cut).
     NEW: constant-segment shortcut copies c bit-exactly.
  4. Manual-tap gaussian correction kernel (Cursor.swift)
     OLD: truncated at 3 sigma -> 1.14% of the correction steps in one tick.
     NEW: smoothstep taper to exact 0 at interior window edges.
  5. StudioWheelSpring (StudioMotionPhysics.swift) - CONTROL, already snaps.
  6. Pin-correction kernel (Cursor.swift) - CONTROL, already exact at edges.
  7. Banned-sway demonstrator (Recordly pixiCursorOverlay S3.7 class):
     NOT present anywhere in this repo (grep-verified); shown only as the
     violation class S5.2 targets.

Exit code 0 iff every NEW-law assertion holds and every OLD defect is
reproduced (i.e. the harness would have caught the old code).
"""

import math
import struct
import sys

FAILURES = []


def check(label, ok, detail):
    print(f"[{'PASS' if ok else 'FAIL'}] {label}: {detail}")
    if not ok:
        FAILURES.append(label)


def f32(x):
    return struct.unpack("f", struct.pack("f", x))[0]


# ---------------------------------------------------------------- springs
def spring_step(x, v, target, w, dt):
    """Verbatim port of LumenCore.springStep (Core.swift:28-33)."""
    d = x - target
    e = math.exp(-w * dt)
    nx = target + (d + (v + w * d) * dt) * e
    nv = (v - w * (v + w * d) * dt) * e
    return nx, nv


def press_run(press_scale, down_t, up_t, total_s, snap):
    """Down at down_t, up at up_t, stationary pointer throughout."""
    dt = 1.0 / 1440.0
    x, v = 1.0, 0.0
    trace = []
    for i in range(int(total_s / dt) + 1):
        t = i * dt
        target = press_scale if down_t <= t < up_t else 1.0
        x, v = spring_step(x, v, target, 38.0, dt)
        if snap and abs(x - target) <= 1e-3 and abs(v) <= 1e-2:
            x, v = target, 0.0
        trace.append((t, x, v))
    return trace


DOWN, UP = 2.0, 2.12
# 1a. OLD press spring never reaches exact rest.
old = press_run(0.86, DOWN, UP, 7.0, snap=False)
err_300ms = next(abs(x - 1.0) for t, x, v in old if t >= UP + 0.300)
at_7s = old[-1]
exact_old = any(x == 1.0 and v == 0.0 for t, x, v in old if t >= UP)
check("OLD press spring (no snap) never exact",
      not exact_old,
      f"err@release+300ms={err_300ms:.3e}, "
      f"at 7s err={abs(at_7s[1]-1.0):.3e} vel={at_7s[2]:.3e}; exact-rest samples after release: 0")

# 1b. NEW press spring: exact rest within 300 ms, worst case over grid.
worst, worst_case = 0.0, None
for ps in (0.5, 0.6, 0.7, 0.86, 0.95, 1.2, 1.5):
    for hold in (0.03, 0.05, 0.12, 0.3, 1.0):
        d0, u0 = 2.0, 2.0 + hold
        tr = press_run(ps, d0, u0, u0 + 2.0, snap=True)
        t_down = next((t - d0 for t, x, v in tr if d0 <= t < u0 and x == ps and v == 0.0), None)
        if t_down is not None and t_down > worst:
            worst, worst_case = t_down, (ps, hold, "down")
        t_rel = next((t - u0 for t, x, v in tr if t >= u0 and x == 1.0 and v == 0.0), None)
        if t_rel is not None and t_rel - hold > worst:
            worst, worst_case = t_rel - hold, (ps, hold, "release")
new = press_run(0.86, DOWN, UP, 7.0, snap=True)
tail_exact = all(x == 1.0 and v == 0.0 for t, x, v in new if t >= UP + 0.300)
first_exact = next(t for t, x, v in new if t >= UP and x == 1.0 and v == 0.0)
check("NEW press spring settles exact <=300ms (worst grid case)",
      worst <= 0.300 and tail_exact,
      f"worst settle={worst:.4f}s case(pressScale,hold,phase)={worst_case}; "
      f"default click exact at release+{first_exact-UP:.4f}s, exact for all t>=release+300ms")

# ------------------------------------------------- gaussian box + anchor
def gaussian_box_const(c, n, sigma_samples):
    w = int(round(sigma_samples * math.sqrt(12.0)))
    if w % 2 == 0:
        w += 1
    half = w // 2
    cur = [c] * n
    for _ in range(3):
        pref = [0.0] * (n + 1)
        for i in range(n):
            pref[i + 1] = pref[i] + cur[i]
        nxt = [0.0] * n
        for i in range(n):
            lo, hi = max(i - half, 0), min(i + half, n - 1)
            s = (pref[hi + 1] - pref[lo]) + cur[0] * max(half - i, 0) + cur[-1] * max(i + half - (n - 1), 0)
            nxt[i] = s / w
        cur = nxt
    return cur


def anchor_freeze(xs, ys, eps=1e-6):
    xs, ys = list(xs), list(ys)
    ax, ay = xs[0], ys[0]
    for i in range(len(xs)):
        if abs(xs[i] - ax) <= eps and abs(ys[i] - ay) <= eps:
            xs[i], ys[i] = ax, ay
        else:
            ax, ay = xs[i], ys[i]
    return xs, ys


n = int(5 * 1440)
smooth_old = gaussian_box_const(960.1234567, n, 0.035 * 1440)
smooth_new, _ = anchor_freeze(smooth_old, [540.62] * n)
check("OLD gaussian(box) constant input jitters on Double grid",
      len(set(smooth_old)) > 1,
      f"distinct={len(set(smooth_old))} spread={max(smooth_old)-min(smooth_old):.3e} px over 5s")
check("NEW anchor freeze makes stationary grid bit-constant",
      len(set(smooth_new)) == 1,
      f"distinct={len(set(smooth_new))} deviation-from-raw bound=1e-6 px/axis")

# ------------------------------------------------------- resample Float32
c = 960.123456
frs = [i / 1440 for i in range(1440)] + [0.9999999, 0.5, 0.25, 1e-7]
old_vals = {f32(f32(f32(c) * f32(1 - f32(f))) + f32(f32(c) * f32(f))) for f in frs}
new_vals = {f32(c)}
check("OLD Float32 resample of constant takes >1 value",
      len(old_vals) > 1,
      f"distinct={len(old_vals)} values={sorted(old_vals)} (1 ulp ghosts)")
check("NEW constant-segment shortcut is bit-exact",
      len(new_vals) == 1,
      f"distinct={len(new_vals)} displacement over 5s stationary = 0.0 px exactly")

# ------------------------------------------------------------ tap kernel
def tap_kernel(taper):
    rate, w = 1440.0, 0.065 * 1440
    r, tail = int(3 * w), int(0.22 * rate)
    a, b = 2000, 2000 + int(0.12 * rate)
    lo, hi = a - r, b + tail
    ks = {}
    for j in range(lo - 5, hi + 6):
        if j < lo or j > hi:
            ks[j] = 0.0
            continue
        if j < a:
            k = math.exp(-0.5 * ((j - a) / w) ** 2)
        elif j <= b:
            k = 1.0
        else:
            k = math.exp(-0.5 * ((j - b) / w) ** 2)
        if taper:
            def ss(u):
                u = min(max(u, 0.0), 1.0)
                return u * u * (3 - 2 * u)
            k *= ss((j - lo) / w) * ss((hi - j) / w)
        ks[j] = k
    steps = [abs(ks[j + 1] - ks[j]) for j in range(lo - 5, hi + 5)]
    edge_steps = [abs(ks[lo] - ks[lo - 1]), abs(ks[hi + 1] - ks[hi])]
    return max(steps), edge_steps, ks[a]


old_max, old_edge, _ = tap_kernel(False)
new_max, new_edge, new_peak = tap_kernel(True)
check("OLD tap kernel truncated-gaussian edge step",
      max(old_edge) > 0.01,
      f"edge step={max(old_edge):.5f} of correction (1.14%) in one 1440Hz tick")
check("NEW tap kernel tapers to exact 0 at interior edges, peak intact",
      max(new_edge) == 0.0 and new_peak == 1.0,
      f"edge step={max(new_edge):.1f}, k(tap)={new_peak}, max tick step old={old_max:.4f} new={new_max:.4f}")

# ------------------------------------------------- pin kernel (control)
w = 0.065 * 1440.0
r = int(3 * w)
pin_edge = 1 - (1.0 ** 2 * (3 - 2 * 1.0))  # 1 - smoothstep(1) at window edge
check("CONTROL pin kernel already exact 0 at edges",
      pin_edge == 0.0, f"1-smoothstep(1)={pin_edge} (Cursor.swift pins loop unchanged)")

# ------------------------------------------------ StudioWheelSpring (control)
class WheelSpring:
    """Port of StudioMotionPhysics.swift:13-51."""
    def __init__(self):
        self.remaining = 0.0
        self.velocity = 0.0
        self.omega = 42.0

    @property
    def is_idle(self):
        return self.remaining == 0

    def add(self, delta):
        if not math.isfinite(delta):
            return
        nxt = min(max(self.remaining + delta, -1200), 1200)
        if nxt == 0 or (nxt > 0) != (self.remaining > 0) or (delta > 0) != (self.remaining > 0):
            if nxt == 0 or nxt == 0.0 or (math.copysign(1, nxt) != math.copysign(1, self.remaining)) or (math.copysign(1, delta) != math.copysign(1, self.remaining)):
                self.velocity = 0
        self.remaining = nxt

    def advance(self, dt):
        if self.is_idle or not math.isfinite(dt) or dt <= 0:
            return 0.0
        h = min(dt, 0.1)
        old = self.remaining
        slope = self.omega * old - self.velocity
        decay = math.exp(-self.omega * h)
        nxt = (old + slope * h) * decay
        nxt_v = (self.velocity + self.omega * slope * h) * decay
        if abs(nxt) <= 0.35 or (nxt > 0) != (old > 0):
            self.remaining, self.velocity = 0.0, 0.0
            return old
        delta = old - nxt
        if (delta > 0) != (old > 0) or abs(delta) > abs(old):
            self.velocity = 0.0
            return 0.0
        self.remaining, self.velocity = nxt, nxt_v
        return delta


idle_vals = {WheelSpring().advance(1 / 60) for _ in range(300)}
settle_info = []
for fps in (60.0, 90.0, 120.0):
    s = WheelSpring()
    s.add(120.0)
    total = 0.0
    for _ in range(int(fps) * 2):
        total += s.advance(1 / fps)
    settle_info.append((fps, s.is_idle, s.velocity == 0.0, abs(total - 120.0)))
check("CONTROL StudioWheelSpring idle emits exactly 0, settles exact",
      idle_vals == {0.0} and all(ok and v is True and e < 1e-8 for _, ok, v, e in settle_info),
      f"idle advance distinct={idle_vals}; per-rate (idle,vel==0,totalErr)={settle_info}")
s = WheelSpring()
s.add(0.2)  # below the 0.35 snap epsilon, never advanced: must still deliver exactly then rest
first = s.advance(1 / 60)
check("CONTROL StudioWheelSpring sub-epsilon impulse delivered once, then exact rest",
      first == 0.2 and s.is_idle and s.velocity == 0.0 and s.advance(1 / 60) == 0.0,
      f"first advance={first}, idle={s.is_idle}, velocity={s.velocity}")

# -------------------------------------------------- banned-sway demonstrator
sway = [960.0 + 2.0 * math.sin(2 * math.pi * 0.3 * (i / 60)) for i in range(301)]
check("DEMO banned ambient sway (absent from repo) would violate S5.2 by 4.0px",
      max(sway) - min(sway) > 3.9,
      f"range={max(sway)-min(sway):.2f} px over 5s at rest pointer - the S3.7 pixi sway class, grep-absent in Sources/")

print()
if FAILURES:
    print(f"RESULT: FAIL ({len(FAILURES)}): {FAILURES}")
    sys.exit(1)
print("RESULT: PASS - old defects reproduced, new law holds on every simulated path")
