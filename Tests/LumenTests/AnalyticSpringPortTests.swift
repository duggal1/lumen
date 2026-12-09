import Foundation
import Testing
import LumenCore

// Equivalence contract for the analytic spring port (plan.md S3.1/S5.1/S5.2).
// Recordly closed-form position recomputed here INDEPENDENTLY (sin/cos and
// sinh/cosh forms, target-delta sign convention) so the production solver is
// checked against the reference formulas, not against itself.

private func recordlyPosition(t: Double, target: Double, x0: Double, v0: Double,
                              stiffness k: Double, damping c: Double, mass m: Double) -> Double {
    let w0 = (k / m).squareRoot()
    let zeta = c / (2 * (k * m).squareRoot())
    let initialDelta = target - x0
    let initialVelocity = -v0
    if zeta < 1 {
        let wd = w0 * (1 - zeta * zeta).squareRoot()
        let env = exp(-zeta * w0 * t)
        return target - env * (((initialVelocity + zeta * w0 * initialDelta) / wd) * sin(wd * t)
                               + initialDelta * cos(wd * t))
    }
    if zeta == 1 {
        return target - exp(-w0 * t) * (initialDelta + (initialVelocity + w0 * initialDelta) * t)
    }
    let wd = w0 * (zeta * zeta - 1).squareRoot()
    let env = exp(-zeta * w0 * t)
    let ft = min(wd * t, 300)
    return target - (env * ((initialVelocity + zeta * w0 * initialDelta) * sinh(ft)
                            + wd * initialDelta * cosh(ft))) / wd
}

private func approx(_ a: Double, _ b: Double, _ tol: Double) -> Bool { abs(a - b) <= tol }

@Test func analyticStepResponseMatchesRecordlyClosedFormAllRegimes() {
    let cases: [(k: Double, c: Double, m: Double)] = [
        (100, 10, 1),   // zeta 0.5 underdamped
        (100, 20, 1),   // zeta 1 critical
        (100, 30, 1),   // zeta 1.5 overdamped
        (340 * 1.12, 58, 1.35), // cursor extended band start, zeta ~0.9
        (100, 21, 1),   // zoom smoothness 0.5, zeta 1.05
        (50, 21 * (1.6).squareRoot(), 1.6), // zoom cinematic, zeta preserved
        (1000, 0, 1),   // undamped boundary (finite-time check only)
    ]
    for cfg in cases {
        let config = AnalyticSpringConfig(stiffness: cfg.k, damping: cfg.c, mass: cfg.m,
                                          restDelta: 0, restSpeed: 0)
        for t in [0.0, 0.01, 0.05, 0.2, 0.7, 1.5, 3.0] {
            let got = AnalyticSpring.evaluate(elapsed: t, initialValue: 2, initialVelocity: 3,
                                            target: 10, config: config).value
            let want = recordlyPosition(t: t, target: 10, x0: 2, v0: 3,
                                        stiffness: cfg.k, damping: cfg.c, mass: cfg.m)
            #expect(approx(got, want, 1e-8 * max(1, abs(want))),
                    "k=\(cfg.k) c=\(cfg.c) m=\(cfg.m) t=\(t): got \(got) want \(want)")
        }
    }
}

@Test func analyticVelocityIsDerivativeOfPosition() {
    let configs = [
        AnalyticSpringConfig(stiffness: 100, damping: 10, mass: 1, restDelta: 0, restSpeed: 0),
        AnalyticSpringConfig(stiffness: 100, damping: 20, mass: 1, restDelta: 0, restSpeed: 0),
        AnalyticSpringConfig(stiffness: 100, damping: 30, mass: 1, restDelta: 0, restSpeed: 0),
    ]
    for config in configs {
        for t in [0.03, 0.25, 1.0] {
            let h = 1e-6
            let ahead = AnalyticSpring.evaluate(elapsed: t + h, initialValue: 2, initialVelocity: 3,
                                                target: 10, config: config).value
            let behind = AnalyticSpring.evaluate(elapsed: t - h, initialValue: 2,
                                                 initialVelocity: 3, target: 10, config: config).value
            let fd = (ahead - behind) / (2 * h)
            let v = AnalyticSpring.evaluate(elapsed: t, initialValue: 2, initialVelocity: 3,
                                            target: 10, config: config).velocity
            #expect(approx(v, fd, 1e-4), "t=\(t): analytic v \(v) vs finite-diff \(fd)")
        }
    }
}

@Test func stationaryTargetDisplacementExactlyZeroOverFiveSeconds() {
    let configs = [
        AnalyticSpringConfig.cursor(smoothing: 0),
        AnalyticSpringConfig.cursor(smoothing: 0.67),
        AnalyticSpringConfig.cursor(smoothing: 2),
        AnalyticSpringConfig.zoomCamera(smoothness: 0.5),
        AnalyticSpringConfig.zoomCamera(smoothness: 0.5, cinematic: true),
        AnalyticSpringConfig.critical(omega: 28),
        AnalyticSpringConfig(stiffness: 100, damping: 10, mass: 1), // underdamped
    ]
    for config in configs {
        var state = AnalyticSpringState(value: 0.37, velocity: 0, initialized: true)
        for _ in 0..<300 { // 5 s at 60 Hz
            let v = state.step(target: 0.37, dt: 1.0 / 60, config: config)
            #expect(v == 0.37 && state.velocity == 0, "stationary state must be bit-exact still")
        }
        // Pure evaluation from rest at target is exactly the target at any t.
        for t in [0.1, 1.0, 5.0, 60.0] {
            let e = AnalyticSpring.evaluate(elapsed: t, initialValue: 0.37, initialVelocity: 0,
                                            target: 0.37, config: config)
            #expect(e.value == 0.37 && e.velocity == 0)
        }
    }
}

@Test func timestepIndependence1kHzVs60HzVs480Hz() {
    // Raw (no rest-snap) config: sequential stepping must equal the closed
    // form to floating-point accuracy; snap behaviour is covered separately.
    let z = AnalyticSpringConfig.zoomCamera(smoothness: 0.5)
    let config = AnalyticSpringConfig(stiffness: z.stiffness, damping: z.damping, mass: z.mass,
                                      restDelta: 0, restSpeed: 0)
    func trajectory(dt: Double) -> [Double] {
        // Step at `dt`, splitting the step that lands on each 1/60 mark so all
        // rates are sampled at identical absolute times.
        var s = AnalyticSpringState(value: 0, velocity: 0, initialized: true)
        var out: [Double] = []
        var t = 0.0
        for mark in 1...120 {
            let target = Double(mark) / 60
            while t < target - 1e-12 {
                let h = min(dt, target - t)
                _ = s.step(target: 10, dt: h, config: config)
                t += h
            }
            out.append(s.value)
        }
        return out
    }
    let hz1k = trajectory(dt: 0.001)
    let hz60 = trajectory(dt: 1.0 / 60)
    let hz480 = trajectory(dt: 1.0 / 480)
    #expect(hz1k.count == 120 && hz60.count == 120 && hz480.count == 120)
    let n = min(hz1k.count, hz60.count)
    var maxDiff = 0.0
    for i in 0..<n { maxDiff = max(maxDiff, abs(hz1k[i] - hz60[i])) }
    var maxDiff480 = 0.0
    for i in 0..<n { maxDiff480 = max(maxDiff480, abs(hz480[i] - hz60[i])) }
    #expect(maxDiff480 < 1e-7, "480Hz vs 60Hz max diff \(maxDiff480)")
    #expect(maxDiff < 1e-7, "1kHz vs 60Hz max diff \(maxDiff)")
    // Closed-form evaluation agrees with sequential stepping (semigroup property).
    let direct = AnalyticSpring.evaluate(elapsed: 2.0, initialValue: 0, initialVelocity: 0,
                                         target: 10, config: config).value
    #expect(approx(hz60[hz60.count - 1], direct, 1e-7))
    #expect(approx(direct, 10, 2e-5), "settled to target by 2s (raw closed-form residual ~1e-5)")
}

@Test func midFlightRetargetCarriesVelocityAndSettlesExact() {
    for config in [AnalyticSpringConfig.zoomCamera(smoothness: 0.5),
                   AnalyticSpringConfig(stiffness: 100, damping: 10, mass: 1, restDelta: 0, restSpeed: 0)] {
        var s = AnalyticSpringState(value: 0, velocity: 0, initialized: true)
        for _ in 0..<15 { _ = s.step(target: 10, dt: 1.0 / 60, config: config) } // 0.25 s mid-flight
        #expect(abs(s.velocity) > 0.1, "must be moving at retarget")
        let before = s.value, vBefore = s.velocity
        // Zero-elapsed retarget probe: state (incl. carried velocity) untouched.
        _ = s.step(target: -3, dt: 0, config: config)
        #expect(s.value == before && s.velocity == vBefore, "retarget must carry velocity, not reset it")
        var last = 0.0
        for _ in 0..<600 { last = s.step(target: -3, dt: 1.0 / 60, config: config) }
        let restCfg = AnalyticSpringConfig(stiffness: config.stiffness, damping: config.damping, mass: config.mass)
        _ = restCfg
        #expect(abs(last - (-3)) < 1e-9, "settles on new target, got \(last)")
    }
}

@Test func directionReversalOvershootGuardForCriticallyAndOverdamped() {
    // Fast incoming velocity aimed past the target: zeta>=1 must clamp to target.
    for (config, dt) in [(AnalyticSpringConfig.zoomCamera(smoothness: 0.5), 0.05),          // zeta 1.05
                         (AnalyticSpringConfig.critical(omega: 10), 0.05),                  // zeta 1
                         (AnalyticSpringConfig(stiffness: 100, damping: 40, mass: 1), 0.1)  // zeta 2 (crosses by 0.08s)
    ] {
        var s = AnalyticSpringState(value: 0, velocity: 80, initialized: true)
        let v = s.step(target: 2, dt: dt, config: config)
        #expect(v == 2 && s.velocity == 0, "overshoot guard snaps exact, got \(v) v=\(s.velocity)")
    }
    // Underdamped is allowed to cross (guard scope is zeta>=1, per reference).
    let under = AnalyticSpringConfig(stiffness: 100, damping: 10, mass: 1, restDelta: 0, restSpeed: 0)
    var crossed = false
    for i in 1...200 {
        let e = AnalyticSpring.evaluate(elapsed: Double(i) * 0.01, initialValue: 0, initialVelocity: 0,
                                        target: 2, config: under)
        if e.value > 2 { crossed = true; break }
    }
    #expect(crossed, "underdamped step response overshoots (documented regime difference)")
    // From rest, zeta>=1 never overshoots at any sampled time.
    for config in [AnalyticSpringConfig.zoomCamera(smoothness: 0.5), AnalyticSpringConfig.critical(omega: 10)] {
        for i in 1...400 {
            let e = AnalyticSpring.evaluate(elapsed: Double(i) * 0.005, initialValue: 0, initialVelocity: 0,
                                            target: 2, config: config)
            #expect(e.value <= 2)
        }
    }
}

@Test func seekDiscontinuityResetsInsteadOfInventingMotion() {
    let config = AnalyticSpringConfig.zoomCamera(smoothness: 0.5)
    for dt in [0.1001, 0.5, 10.0, Double.nan, Double.infinity] {
        var s = AnalyticSpringState(value: 1, velocity: 25, initialized: true)
        let v = s.step(target: 7, dt: dt, config: config)
        #expect(v == 7 && s.velocity == 0 && s.initialized, "dt=\(dt) must reset to target")
    }
    // Boundary: exactly 100 ms is a normal analytic step, not a reset.
    var s = AnalyticSpringState(value: 1, velocity: 0, initialized: true)
    let v01 = s.step(target: 7, dt: 0.1, config: config)
    #expect(v01 != 7 && v01 > 1, "dt=0.1s is continuous motion, got \(v01)")
    // Non-positive dt is a no-op (zero elapsed), state preserved.
    var s2 = AnalyticSpringState(value: 1, velocity: 25, initialized: true)
    #expect(s2.step(target: 7, dt: 0, config: config) == 1 && s2.velocity == 25)
    #expect(s2.step(target: 7, dt: -1, config: config) == 1 && s2.velocity == 25)
}

@Test func restSnapLandsBitExactAndStays() {
    let config = AnalyticSpringConfig.critical(omega: 6) // default rest thresholds
    var s = AnalyticSpringState(value: 0, velocity: 0, initialized: true)
    var snappedAt = -1
    for i in 1...600 {
        _ = s.step(target: 1, dt: 1.0 / 60, config: config)
        if s.value == 1 && s.velocity == 0 && snappedAt < 0 { snappedAt = i }
        if snappedAt >= 0 { #expect(s.value == 1 && s.velocity == 0, "stays bit-exact after snap") }
    }
    #expect(snappedAt > 0 && snappedAt < 600, "snap must occur within 10 s, at step \(snappedAt)")
    // Already within thresholds: immediate exact snap.
    var near = AnalyticSpringState(value: 1 + config.restDelta / 2, velocity: 0.001, initialized: true)
    #expect(near.step(target: 1, dt: 1.0 / 60, config: config) == 1 && near.velocity == 0)
}

@Test func configFactoriesMatchReferenceParameters() {
    // Zoom: smoothness 0.5 -> scaled 1 -> k=100, c=21, m=1, zeta=1.05.
    let z = AnalyticSpringConfig.zoomCamera(smoothness: 0.5)
    #expect(z.stiffness == 100 && z.damping == 21 && z.mass == 1)
    #expect(approx(z.dampingRatio, 1.05, 1e-12))
    #expect(z.restDelta == 0.0005 && z.restSpeed == 0.015)
    // Zoom 0 -> snapped config.
    let z0 = AnalyticSpringConfig.zoomCamera(smoothness: 0)
    #expect(z0.stiffness == 1000 && z0.damping == 100 && z0.mass == 1)
    #expect(z0.restDelta == 0.0001 && z0.restSpeed == 0.001)
    // Zoom cinematic: mass x1.6, damping x sqrt(1.6), zeta preserved, omega0 / sqrt(1.6).
    let zc = AnalyticSpringConfig.zoomCamera(smoothness: 0.5, cinematic: true)
    #expect(approx(zc.mass, 1.6, 1e-12))
    #expect(approx(zc.damping, 21 * (1.6).squareRoot(), 1e-12))
    #expect(approx(zc.dampingRatio, z.dampingRatio, 1e-12), "cinematic preserves damping ratio")
    #expect(approx(zc.undampedAngularFreq, z.undampedAngularFreq / (1.6).squareRoot(), 1e-12))
    #expect(zc.stiffness == z.stiffness)
    // Cursor bands.
    let c0 = AnalyticSpringConfig.cursor(smoothing: 0)
    #expect(c0.stiffness == 1000 && c0.damping == 100 && c0.mass == 1 && c0.restSpeed == 0.001)
    let cLegacy = AnalyticSpringConfig.cursor(smoothing: 0.25) // legacyNormalized 0.5
    #expect(approx(cLegacy.stiffness, (760 - 210) * 1.12, 1e-9))
    #expect(cLegacy.damping == 46 && approx(cLegacy.mass, 1.125, 1e-12))
    let cExt = AnalyticSpringConfig.cursor(smoothing: 2) // extendedNormalized 1
    #expect(approx(cExt.stiffness, (340 - 180) * 1.12, 1e-9))
    #expect(cExt.damping == 80 && approx(cExt.mass, 1.8, 1e-12))
    // Cursor cinematic style: Recordly multiplies mass AND damping by 1.6.
    let cc = AnalyticSpringConfig.cursor(smoothing: 0.25, cinematic: true)
    #expect(approx(cc.mass, cLegacy.mass * 1.6, 1e-12) && approx(cc.damping, cLegacy.damping * 1.6, 1e-12))
    // Tuning multipliers clamp to [0.25, 3]; non-finite -> 1.
    let tuned = AnalyticSpringConfig.zoomCamera(smoothness: 0.5,
        tuning: .init(stiffnessMultiplier: 100, dampingMultiplier: -5, massMultiplier: .nan))
    #expect(tuned.stiffness == 300 && tuned.damping == 21 * 0.25 && tuned.mass == 1)
    // Critical factory: zeta == 1.
    #expect(approx(AnalyticSpringConfig.critical(omega: 28).dampingRatio, 1, 1e-9))
    #expect(approx(AnalyticSpringConfig.omega(10, dampingRatio: 0.5).dampingRatio, 0.5, 1e-12))
}

@Test func legacySpringStepIsBitIdenticalCriticalPath() {
    // Deterministic pseudo-random vectors; springStep (legacy free function) must
    // match analyticSpringStep exactly, and the critical config evaluate closely.
    var seed = 12345
    func rnd() -> Double { seed = (seed &* 1103515245 &+ 12345) & 0x7fffffff; return Double(seed) / Double(0x7fffffff) }
    for _ in 0..<500 {
        let x0 = rnd() * 4 - 2, v0 = rnd() * 6 - 3, tgt = rnd() * 4 - 2
        let w = 0.5 + rnd() * 40, dt = 1.0 / 480
        var a = x0, av = v0, b = x0, bv = v0
        springStep(&a, &av, target: tgt, omega: w, dt: dt)
        analyticSpringStep(&b, &bv, target: tgt, omega: w, dt: dt)
        #expect(a == b && av == bv, "legacy vs analytic critical must be bit-identical")
        let e = AnalyticSpring.evaluate(elapsed: dt, initialValue: x0, initialVelocity: v0,
                                        target: tgt, config: .critical(omega: w))
        #expect(approx(e.value, a, 1e-9) && approx(e.velocity, av, 1e-7))
    }
}

@Test func hostileInputsStayFiniteAndRecoverable() {
    let badConfigs = [
        AnalyticSpringConfig(stiffness: .nan, damping: 10, mass: 1),
        AnalyticSpringConfig(stiffness: 100, damping: .infinity, mass: 1),
        AnalyticSpringConfig(stiffness: 100, damping: 10, mass: -2),
        AnalyticSpringConfig(stiffness: 0, damping: -5, mass: 0),
        AnalyticSpringConfig(stiffness: 1e15, damping: 1e7, mass: 1e-9),
        AnalyticSpringConfig(stiffness: 1e-12, damping: 0, mass: 1e12),
    ]
    for config in badConfigs {
        var s = AnalyticSpringState(value: 0.5, velocity: 0, initialized: true)
        for _ in 0..<120 {
            let v = s.step(target: 3, dt: 1.0 / 60, config: config)
            #expect(v.isFinite && s.velocity.isFinite, "hostile config must stay finite")
        }
    }
    // NaN target: hold position, zero velocity, recover on next valid step.
    let config = AnalyticSpringConfig.critical(omega: 10)
    var s = AnalyticSpringState(value: 2, velocity: 5, initialized: true)
    #expect(s.step(target: .nan, dt: 1.0 / 60, config: config) == 2 && s.velocity == 0)
    #expect(s.step(target: 4, dt: 0.5, config: config) == 4, "seek reset recovers after hostile input")
    // Uninitialized state snaps to first target (reference behaviour).
    var fresh = AnalyticSpringState(value: 99, velocity: 12)
    #expect(fresh.step(target: 5, dt: 1.0 / 60, config: config) == 5 && fresh.velocity == 0 && fresh.initialized)
    // Huge damping ratio: overdamped branch stable over long horizons.
    let heavy = AnalyticSpringConfig(stiffness: 100, damping: 1e6, mass: 1, restDelta: 0, restSpeed: 0)
    for t in [0.001, 0.1, 1.0, 10.0] {
        let e = AnalyticSpring.evaluate(elapsed: t, initialValue: 0, initialVelocity: 0, target: 1, config: heavy)
        #expect(e.value.isFinite && e.velocity.isFinite && e.value >= 0 && e.value <= 1)
    }
}

@Test func pureEvaluationIsDeterministicUnderScrub() {
    let config = AnalyticSpringConfig.zoomCamera(smoothness: 0.75)
    let a = AnalyticSpring.evaluate(elapsed: 0.84, initialValue: 1, initialVelocity: -2, target: 6, config: config)
    let b = AnalyticSpring.evaluate(elapsed: 0.84, initialValue: 1, initialVelocity: -2, target: 6, config: config)
    #expect(a.value == b.value && a.velocity == b.velocity)
    // Sequential stepping in two chunks equals one evaluation (no drift).
    var s = AnalyticSpringState(value: 1, velocity: -2, initialized: true)
    for _ in 0..<25 { _ = s.step(target: 6, dt: 0.02, config: config) }
    for _ in 0..<17 { _ = s.step(target: 6, dt: 0.02, config: config) }
    #expect(approx(s.value, a.value, 1e-7) && approx(s.velocity, a.velocity, 1e-6))
}
