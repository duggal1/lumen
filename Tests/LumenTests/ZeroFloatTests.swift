import Foundation
import Testing
import LumenCore
import LumenProject
@testable import LumenDirector
@testable import LumenUI

// plan.md §5.2 ZERO-FLOAT LAW suite (Track 5 / A05).
// Stationary pointer + static scene => rendered cursor displacement
// exactly 0.0 px and camera transform constant; springs snap to exact
// rest (position == target, velocity == 0) inside epsilon; click
// impulse decays to exact rest within 300 ms. Named for the law.

private let zfSource = SourceInfo(width: 1920, height: 1080, fps: 60, duration: 6, backingScale: 1, originX: 0, originY: 0)

/// Stationary pointer held at a non-integer position for the whole take.
private func zfStationaryEvents(x: Float = 960.37, y: Float = 540.62) -> [InputEvent] {
    (1...23).map { InputEvent(t: Double($0) * 0.25, kind: .move, x: x, y: y) }
}

private func zfDerive(events: [InputEvent], taps: [TapIndicator] = [], configure: (inout Timeline) -> Void = { _ in }) -> Timeline {
    var tl = Timeline(duration: 6)
    tl.audio.speedRampsAuto = false
    tl.camera.autoZoom = false
    tl.cursor.idleHide = nil
    tl.cursor.glide = 0
    tl.cursor.loop = nil
    tl.overlays.taps = taps
    configure(&tl)
    return Director.derive(tl, input: DirectorInput(events: events, source: zfSource), revision: 1)
}

@Test func zeroFloatStationaryCursorExactlyZeroDisplacementForFiveSeconds() {
    let out = zfDerive(events: zfStationaryEvents())
    guard let c = out.derived?.cursor, c.x.count > Int(5 * gridRate) else {
        Issue.record("no cursor track"); return
    }
    let first = Int(1.0 * gridRate)
    let x0 = c.x[first], y0 = c.y[first]
    // Every sample from 1s to the end of the take is bit-identical:
    // displacement is exactly 0.0 px, not merely below a tolerance.
    #expect(c.x[first...].allSatisfy { $0 == x0 }, "stationary cursor x wandered from \(x0)")
    #expect(c.y[first...].allSatisfy { $0 == y0 }, "stationary cursor y wandered from \(y0)")
    #expect(c.press[first...].allSatisfy { $0 == 1.0 }, "press scale must rest at exactly 1 with no clicks")
    // The evaluated frame agrees and reports exactly zero velocity.
    let f1 = out.evaluate(at: 2.0), f2 = out.evaluate(at: 3.5), f3 = out.evaluate(at: 5.5)
    #expect(f1.cursor.position == f2.cursor.position && f2.cursor.position == f3.cursor.position)
    #expect(f1.cursor.velocity == .zero && f3.cursor.velocity == .zero)
    #expect(abs(f1.cursor.position.x - 960.37) < 0.01 && abs(f1.cursor.position.y - 540.62) < 0.01,
        "stationary cursor must sit on the recorded pointer, got \(f1.cursor.position)")
}

@Test func zeroFloatStaticSceneCameraBitConstantForFiveSeconds() {
    let out = zfDerive(events: zfStationaryEvents(x: 700, y: 400))
    // With autoZoom off and no zoom segments the solver legitimately
    // short-circuits to a 2-sample exact-rest fallback track; the §5.2 law
    // is bit-constancy of the samples that exist plus the evaluated frame.
    guard let cam = out.derived?.camera, !cam.nx.isEmpty else {
        Issue.record("no camera track"); return
    }
    let first = min(Int(1.0 * cam.rate), cam.nx.count - 1)
    #expect(cam.nx[first...].allSatisfy { $0 == cam.nx[first] }, "camera nx moved on a static scene")
    #expect(cam.ny[first...].allSatisfy { $0 == cam.ny[first] }, "camera ny moved on a static scene")
    #expect(cam.lz[first...].allSatisfy { $0 == cam.lz[first] }, "camera lz (log zoom) moved on a static scene")
    let f1 = out.evaluate(at: 2.0), f2 = out.evaluate(at: 5.5)
    #expect(f1.cameraCenter == f2.cameraCenter && f1.cameraScale == f2.cameraScale,
        "evaluated camera transform must be constant on a static scene")
}

@Test func zeroFloatPressImpulseSettlesExactlyWithin300ms() {
    var events = zfStationaryEvents(x: 960, y: 540)
    events.append(InputEvent(t: 2.0, kind: .down, x: 960, y: 540))
    events.append(InputEvent(t: 2.12, kind: .up, x: 960, y: 540))
    let out = zfDerive(events: events.sorted { $0.t < $1.t })
    guard let c = out.derived?.cursor, c.press.count > Int(3 * gridRate) else {
        Issue.record("no cursor track"); return
    }
    func press(at t: Double) -> Float { c.press[min(Int(t * gridRate), c.press.count - 1)] }
    #expect(press(at: 1.5) == 1.0, "press must be exactly at rest before the click")
    #expect(press(at: 2.06) < 0.95, "click impulse must actually depress the cursor, got \(press(at: 2.06))")
    // First sample at/after release that is exactly 1.0 and never leaves.
    let releaseTick = Int(2.12 * gridRate)
    var settleTick: Int? = nil
    for i in releaseTick..<c.press.count where c.press[i] == 1.0 {
        if c.press[i...].allSatisfy({ $0 == 1.0 }) { settleTick = i; break }
    }
    guard let s = settleTick else {
        Issue.record("press scale never returns to exactly 1.0 after release"); return
    }
    let settleSeconds = Double(s) / gridRate - 2.12
    #expect(settleSeconds <= 0.300, "click impulse took \(settleSeconds)s to reach exact rest (>300ms law)")
    #expect(c.press[s...].allSatisfy { $0 == 1.0 }, "press scale left exact rest after settling")
}

@Test func zeroFloatTapCorrectionReturnsExactlyToStationaryAnchor() {
    let taps = [TapIndicator(t: 3.0, x: 700, y: 300)]
    let out = zfDerive(events: zfStationaryEvents(x: 500.25, y: 400.75), taps: taps)
    guard let c = out.derived?.cursor, c.x.count > Int(5 * gridRate) else {
        Issue.record("no cursor track"); return
    }
    let before = Int(2.5 * gridRate)          // before the correction window opens (3.0-0.195s)
    let after = Int(3.6 * gridRate)           // after hold (3.12s) + tail (0.22s) + margin
    #expect(c.x[before...Int(2.8 * gridRate)].allSatisfy { $0 == c.x[before] },
        "cursor wandered before the tap window")
    #expect(c.x[after...].allSatisfy { $0 == c.x[before] },
        "cursor did not return bit-exactly to its stationary anchor after the tap tail")
    #expect(c.y[after...].allSatisfy { $0 == c.y[before] },
        "cursor y did not return bit-exactly to its stationary anchor after the tap tail")
    // The tap itself is honoured at its tick.
    let atTap = Int(3.05 * gridRate)
    #expect(abs(c.x[atTap] - 700) < 1.0 && abs(c.y[atTap] - 300) < 1.0,
        "tap hold must place the cursor on the tap, got (\(c.x[atTap]), \(c.y[atTap]))")
}

@Test func zeroFloatSeekDiscontinuityIsPureFunctionOfTime() {
    let out = zfDerive(events: zfStationaryEvents())
    // Seek backwards and forwards: the frame at a timestamp must not
    // depend on what was evaluated before it (no stateful drift, §5.1).
    let a = out.evaluate(at: 4.5)
    _ = out.evaluate(at: 0.8)
    _ = out.evaluate(at: 5.9)
    let b = out.evaluate(at: 4.5)
    #expect(a.cursor.position == b.cursor.position && a.cursor.press == b.cursor.press,
        "cursor frame changed after seeking away and back")
    #expect(a.cameraCenter == b.cameraCenter && a.cameraScale == b.cameraScale,
        "camera frame changed after seeking away and back")
    // Across a seek into the stationary stretch, cursor rest is exact.
    let c1 = out.evaluate(at: 3.0), c2 = out.evaluate(at: 5.0)
    #expect(c1.cursor.position == c2.cursor.position && c1.cursor.velocity == .zero,
        "stationary stretch after seek must be bit-constant at rest")
}

@Test func zeroFloatWheelSpringIdleEmitsExactlyZeroAndRestsExact() {
    var spring = StudioWheelSpring()
    for _ in 0..<300 {
        #expect(spring.advance(dt: 1 / 60.0) == 0)
        #expect(spring.isIdle && spring.velocity == 0)
    }
    spring.add(120)
    var total = 0.0
    for _ in 0..<240 { total += spring.advance(dt: 1 / 90.0) }
    #expect(spring.isIdle && spring.remaining == 0 && spring.velocity == 0,
        "wheel spring must snap to exact rest with zero velocity")
    #expect(abs(total - 120) < 1e-8, "wheel spring must deliver its full impulse, got \(total)")
    #expect(spring.advance(dt: 1 / 90.0) == 0, "idle wheel spring emitted movement")
    // Sub-epsilon impulse: delivered once, exactly, then exact rest.
    var small = StudioWheelSpring()
    small.add(0.2)
    #expect(small.advance(dt: 1 / 60.0) == 0.2)
    #expect(small.isIdle && small.velocity == 0 && small.advance(dt: 1 / 60.0) == 0)
}
