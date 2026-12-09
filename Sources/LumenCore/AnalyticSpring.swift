import Foundation

/// Closed-form damped-harmonic-oscillator spring (Hooke's law F = -kx - cv),
/// reimplemented in Swift from the reference formulas in Recordly's
/// `motionSmoothing.ts` (see Docs/PORTING-FROM-RECORDLY.md). Behaviour ported:
/// under/critical/over-damped closed-form solution, velocity carried across
/// retargets, overshoot guard for zeta >= 1, epsilon rest-snap (zero-float law,
/// plan.md S5.2), and a seek discontinuity reset for dt > 100 ms.
///
/// Two deliberate refinements over the reference step function, both strictly
/// more exact: velocity is the analytic derivative of the closed form (the
/// reference forward-differences it at 1e-4 s), and the overdamped branch uses
/// the stable two-exponential form (roots r1, r2 with r1 computed as w0^2/r2
/// to avoid cancellation) instead of sinh/cosh with a capped argument. The
/// position formulas are algebraically identical in all three regimes; the
/// equivalence tests recompute the reference forms independently.
///
/// Lumen's pre-existing `springStep`/`Spring3` are the zeta = 1 special case of
/// this core (omega = undamped angular frequency), so the offline camera bake,
/// its quiescence snap, jerk-bounded runways and safe-zone follow all keep
/// their behaviour while evaluating through one solver.
public struct AnalyticSpringConfig: Sendable, Equatable {
    public var stiffness: Double
    public var damping: Double
    public var mass: Double
    public var restDelta: Double
    public var restSpeed: Double

    /// Hostile-parameter sanitisation: non-finite or non-positive stiffness /
    /// mass fall back to 1, negative or non-finite damping to 0, rest
    /// thresholds to the reference defaults (5e-4 / 2e-2). A sanitised config
    /// always yields finite omega0/zeta, so stepping can never poison state.
    public init(stiffness: Double, damping: Double, mass: Double,
                restDelta: Double = 0.0005, restSpeed: Double = 0.02) {
        self.stiffness = stiffness.isFinite && stiffness > 0 ? stiffness : 1
        self.damping = damping.isFinite && damping >= 0 ? damping : 0
        self.mass = mass.isFinite && mass > 0 ? mass : 1
        self.restDelta = restDelta.isFinite && restDelta >= 0 ? restDelta : 0.0005
        self.restSpeed = restSpeed.isFinite && restSpeed >= 0 ? restSpeed : 0.02
    }

    /// omega0 = sqrt(k/m)
    public var undampedAngularFreq: Double { (stiffness / mass).squareRoot() }
    /// zeta = c / (2 sqrt(k m)); <1 underdamped, =1 critical, >1 overdamped.
    public var dampingRatio: Double { damping / (2 * (stiffness * mass).squareRoot()) }

    /// Critically damped config at angular frequency `omega` (the Lumen
    /// `springStep` parameterisation): k = omega^2, c = 2*omega, m = 1.
    public static func critical(omega: Double, restDelta: Double = 0.0005,
                                restSpeed: Double = 0.02) -> AnalyticSpringConfig {
        let w = omega.isFinite && omega > 0 ? omega : 1
        return AnalyticSpringConfig(stiffness: w * w, damping: 2 * w, mass: 1,
                                    restDelta: restDelta, restSpeed: restSpeed)
    }

    /// Config from angular frequency and damping ratio directly: k = w^2,
    /// c = 2*zeta*w, m = 1.
    public static func omega(_ w: Double, dampingRatio zeta: Double,
                             restDelta: Double = 0.0005, restSpeed: Double = 0.02) -> AnalyticSpringConfig {
        let ww = w.isFinite && w > 0 ? w : 1
        let z = zeta.isFinite && zeta >= 0 ? zeta : 1
        return AnalyticSpringConfig(stiffness: ww * ww, damping: 2 * z * ww, mass: 1,
                                    restDelta: restDelta, restSpeed: restSpeed)
    }

    /// Multipliers clamped to [0.25, 3]; non-finite multipliers become 1
    /// (reference `clampSpringMultiplier`).
    public func applying(tuning: AnalyticSpringTuning) -> AnalyticSpringConfig {
        func clamp(_ v: Double?) -> Double {
            guard let v, v.isFinite else { return 1 }
            return min(3, max(0.25, v))
        }
        return AnalyticSpringConfig(stiffness: stiffness * clamp(tuning.stiffnessMultiplier),
                                    damping: damping * clamp(tuning.dampingMultiplier),
                                    mass: mass * clamp(tuning.massMultiplier),
                                    restDelta: restDelta, restSpeed: restSpeed)
    }

    /// Cinematic camera preset: mass x1.6 and damping x sqrt(1.6), which
    /// preserves the damping ratio while omega0 slows by sqrt(1.6)
    /// (reference zoom-camera cinematic rule).
    public var cinematicPreservingDampingRatio: AnalyticSpringConfig {
        AnalyticSpringConfig(stiffness: stiffness, damping: damping * (1.6).squareRoot(),
                             mass: mass * 1.6, restDelta: restDelta, restSpeed: restSpeed)
    }

    /// Cursor configurations by smoothing factor in [0, 2] (reference
    /// `getCursorSpringConfig` bands). `cinematic` applies the reference
    /// cursor-cinematic rule (mass and damping both x1.6, i.e. zeta x sqrt(1.6))
    /// — deliberately distinct from the zeta-preserving zoom cinematic above.
    public static func cursor(smoothing: Double, tuning: AnalyticSpringTuning = .init(),
                              cinematic: Bool = false) -> AnalyticSpringConfig {
        let s = smoothing.isFinite ? min(2, max(0, smoothing)) : 0
        var base: AnalyticSpringConfig
        if s <= 0 {
            base = AnalyticSpringConfig(stiffness: 1000, damping: 100, mass: 1,
                                        restDelta: 0.0001, restSpeed: 0.001)
        } else if s <= 0.5 {
            let n = min(1, max(0, s / 0.5))
            base = AnalyticSpringConfig(stiffness: (760 - n * 420) * 1.12, damping: 34 + n * 24,
                                        mass: 0.85 + n * 0.55, restDelta: 0.0002, restSpeed: 0.01)
        } else {
            let n = min(1, max(0, (s - 0.5) / 1.5))
            base = AnalyticSpringConfig(stiffness: (340 - n * 180) * 1.12, damping: 58 + n * 22,
                                        mass: 1.35 + n * 0.45, restDelta: 0.0002, restSpeed: 0.01)
        }
        base = base.applying(tuning: tuning)
        if cinematic {
            base = AnalyticSpringConfig(stiffness: base.stiffness, damping: base.damping * 1.6,
                                        mass: base.mass * 1.6, restDelta: base.restDelta,
                                        restSpeed: base.restSpeed)
        }
        return base
    }

    /// Zoom-camera configurations by smoothness in [0, 1] (reference
    /// `getZoomSpringConfig`): slider 0 is the snapped config; otherwise the
    /// 0-1 slider maps onto the internal 0-2 range (k = 100/scaled, c = 21,
    /// m = scaled, zeta ~= 1.05 at smoothness 0.5). `cinematic` preserves the
    /// damping ratio (see `cinematicPreservingDampingRatio`).
    public static func zoomCamera(smoothness: Double = 0.5, tuning: AnalyticSpringTuning = .init(),
                                  cinematic: Bool = false) -> AnalyticSpringConfig {
        let s = smoothness.isFinite ? min(1, max(0, smoothness)) : 0.5
        if s <= 0 {
            return AnalyticSpringConfig(stiffness: 1000, damping: 100, mass: 1,
                                        restDelta: 0.0001, restSpeed: 0.001).applying(tuning: tuning)
        }
        let scaled = s * 2
        let base = AnalyticSpringConfig(stiffness: 100 / scaled, damping: 21, mass: scaled,
                                        restDelta: 0.0005, restSpeed: 0.015).applying(tuning: tuning)
        return cinematic ? base.cinematicPreservingDampingRatio : base
    }
}

public struct AnalyticSpringTuning: Sendable, Equatable {
    public var stiffnessMultiplier: Double?
    public var dampingMultiplier: Double?
    public var massMultiplier: Double?
    public init(stiffnessMultiplier: Double? = nil, dampingMultiplier: Double? = nil,
                massMultiplier: Double? = nil) {
        self.stiffnessMultiplier = stiffnessMultiplier
        self.dampingMultiplier = dampingMultiplier
        self.massMultiplier = massMultiplier
    }
}

/// Scalar spring state. Value semantics; the bake and live camera keep one per
/// channel. `initialized == false` means the next step snaps to its target
/// (reference `createSpringState`/`resetSpringState` behaviour on (re)seek).
public struct AnalyticSpringState: Sendable {
    public var value: Double
    public var velocity: Double
    public var initialized: Bool

    public init(value: Double = 0, velocity: Double = 0, initialized: Bool = false) {
        self.value = value
        self.velocity = velocity
        self.initialized = initialized
    }

    /// Reference reset: optionally set the value, zero velocity, mark
    /// uninitialized so the next step snaps exactly to its target.
    public mutating func reset(to newValue: Double? = nil) {
        if let newValue, newValue.isFinite { value = newValue }
        velocity = 0
        initialized = false
    }

    /// Advance by `dt` seconds toward `target` with the exact closed form.
    /// - dt non-finite or > 100 ms: seek discontinuity — snap to target with
    ///   zero velocity; motion is never invented across a discontinuity.
    /// - dt <= 0: no-op, state (including carried velocity) preserved.
    /// - Non-finite target: hold position, zero velocity (hostile-input guard);
    ///   the state stays finite and recoverable.
    /// - Within restDelta/restSpeed of rest: snap to exact rest (position ==
    ///   target, velocity == 0), so a settled channel is bit-exact still.
    /// - zeta >= 1 overshoot guard: a step that would cross the target snaps
    ///   to it with zero velocity (reference reversal guard).
    @discardableResult
    public mutating func step(target: Double, dt: Double, config: AnalyticSpringConfig) -> Double {
        if !initialized || !value.isFinite {
            if target.isFinite { value = target }
            velocity = 0
            initialized = true
            return value
        }
        guard target.isFinite else { velocity = 0; return value }
        if !dt.isFinite || dt > AnalyticSpring.discontinuityThreshold {
            value = target
            velocity = 0
            return value
        }
        if dt <= 0 { return value }
        if abs(target - value) <= config.restDelta, abs(velocity) <= config.restSpeed {
            value = target
            velocity = 0
            return value
        }
        let solved = AnalyticSpring.evaluate(elapsed: dt, initialValue: value,
                                             initialVelocity: velocity, target: target, config: config)
        if config.dampingRatio >= 1 - AnalyticSpring.criticalTolerance {
            let crossed = (value <= target && solved.value > target)
                || (value >= target && solved.value < target)
            if crossed {
                value = target
                velocity = 0
                return value
            }
        }
        if abs(target - solved.value) <= config.restDelta, abs(solved.velocity) <= config.restSpeed {
            value = target
            velocity = 0
        } else {
            value = solved.value
            velocity = solved.velocity
        }
        return value
    }
}

public enum AnalyticSpring {
    /// Steps larger than this are seeks/discontinuities, never motion.
    public static let discontinuityThreshold = 0.1
    /// |zeta - 1| below this evaluates as critically damped (guards the
    /// underdamped branch's 1/omega_d singularity at zeta -> 1).
    public static let criticalTolerance = 1e-12

    /// Pure closed-form evaluation at `elapsed` seconds from the given initial
    /// state: deterministic at any evaluation rate (scrub/step safe), no
    /// rest-snap or overshoot guard — those live in `AnalyticSpringState.step`.
    /// Negative or non-finite elapsed returns the initial state unchanged.
    public static func evaluate(elapsed t: Double, initialValue x0: Double, initialVelocity v0: Double,
                                target: Double, config: AnalyticSpringConfig)
        -> (value: Double, velocity: Double) {
        guard t.isFinite, t > 0 else { return (x0, t == 0 && t.isFinite ? v0 : (t.isFinite ? v0 : 0)) }
        let w0 = config.undampedAngularFreq
        let zeta = config.dampingRatio
        let d0 = x0 - target
        if zeta < 1 - criticalTolerance {
            // Underdamped: e^{-a t} (d0 cos(wd t) + B sin(wd t)), a = zeta*w0.
            let a = zeta * w0
            let wd = w0 * (1 - zeta * zeta).squareRoot()
            let b = (v0 + a * d0) / wd
            let env = exp(-a * t)
            let c = cos(wd * t), s = sin(wd * t)
            return (target + env * (d0 * c + b * s),
                    env * ((b * wd - a * d0) * c - (d0 * wd + a * b) * s))
        }
        if zeta > 1 + criticalTolerance {
            // Overdamped: alpha e^{r1 t} + beta e^{r2 t}, r1*r2 = w0^2,
            // r2 = -(zeta*w0 + wd), r1 = w0^2/r2 (cancellation-stable).
            let wd = w0 * (zeta * zeta - 1).squareRoot()
            let r2 = -(zeta * w0 + wd)
            let r1 = w0 * w0 / r2
            let alpha = (v0 - r2 * d0) / (r1 - r2)
            let beta = d0 - alpha
            let e1 = exp(r1 * t), e2 = exp(r2 * t)
            return (target + alpha * e1 + beta * e2, alpha * r1 * e1 + beta * r2 * e2)
        }
        return critical(elapsed: t, initialValue: x0, initialVelocity: v0, target: target, omega: w0)
    }

    /// Critically damped closed form at angular frequency `omega`, written
    /// with the exact arithmetic of the legacy `springStep` so the existing
    /// production path is bit-identical.
    static func critical(elapsed t: Double, initialValue x0: Double, initialVelocity v0: Double,
                         target: Double, omega w: Double) -> (value: Double, velocity: Double) {
        let d = x0 - target, e = exp(-w * t)
        let nx = target + (d + (v0 + w * d) * t) * e
        let nv = (v0 - w * (v0 + w * d) * t) * e
        return (nx, nv)
    }
}

/// The legacy critically damped step, now evaluated through the analytic core
/// (zeta = 1 branch). Arithmetic is unchanged from the pre-port implementation,
/// so every existing `springStep` caller keeps bit-identical results.
public func analyticSpringStep(_ x: inout Double, _ v: inout Double, target: Double, omega w: Double, dt: Double) {
    let r = AnalyticSpring.critical(elapsed: dt, initialValue: x, initialVelocity: v, target: target, omega: w)
    x = r.value
    v = r.velocity
}
