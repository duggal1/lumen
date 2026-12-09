import Foundation
import Testing
import LumenCore

// Equivalence contract for the directional-blur analysis port (plan.md S3.3).
// Vectors mirror the reference suite's geometry (800x600 mask on 1000x800 stage).

private let blurMask = PxRect(x: 0, y: 0, w: 800, h: 600)
private let blurStage = SIMD2<Double>(1000, 800)

private func analyzeBlur(scale: Double, centerMoveX: Double, centerMoveY: Double = 0,
                         tuning: CameraMotionBlurTuning = .standard,
                         dt: Double = 1.0 / 60, amount: Double = 0.5) -> CameraMotionBlurAnalysis? {
    let prev = CameraTransform(scale: 1, x: 0, y: 0)
    let cur = CameraTransform(scale: scale,
                              x: centerMoveX - (scale - 1) * 400,
                              y: centerMoveY - (scale - 1) * 300)
    return CameraMotionBlur.analyze(
        previous: CameraMotionBlur.quad(baseMask: blurMask, transform: prev),
        current: CameraMotionBlur.quad(baseMask: blurMask, transform: cur),
        stageSize: blurStage, amount: amount, tuning: tuning, deltaSeconds: dt)
}

@Test func blurRoutesFastPansWithScaleEitherDirection() {
    for scale in [1.01, 0.99] {
        for direction in [-1.0, 1.0] {
            let r = analyzeBlur(scale: scale, centerMoveX: direction * 120, centerMoveY: direction * 24)
            #expect(r?.mode == .move)
            #expect((r?.moveBlurVelocity.x ?? 0) * direction > 0)
            #expect(r?.zoomStrength == 0)
        }
    }
}

@Test func blurPreservesOffCentreZooms() {
    for scale in [1.01, 0.99] {
        let r = analyzeBlur(scale: scale, centerMoveX: (scale - 1) * 400, centerMoveY: (scale - 1) * 300)
        #expect(r?.mode == .zoom, "scale \(scale) must classify zoom")
        #expect((r?.zoomStrength ?? 0) > 0)
        #expect(r?.moveBlurVelocity == SIMD2<Double>.zero)
        #expect(abs((r?.zoomCenter.x ?? 99)) < 1e-6 && abs((r?.zoomCenter.y ?? 99)) < 1e-6,
                "zoom centre at the corner pivot, got \(String(describing: r?.zoomCenter))")
    }
}

@Test func blurModeRoutingAtSizeDominanceBoundary() {
    // 1% growth of an 800x600 card has size delta (8,6) of length 10.
    #expect(analyzeBlur(scale: 1.01, centerMoveX: 9)?.mode == .zoom)
    #expect(analyzeBlur(scale: 1.01, centerMoveX: 10)?.mode == .move)
    #expect(analyzeBlur(scale: 1.01, centerMoveX: 11)?.mode == .move)
}

@Test func blurSelectsActiveModeBelowVelocityThreshold() {
    var panTuned = CameraMotionBlurTuning.standard
    panTuned.panVelocityThreshold = 10_000
    #expect(analyzeBlur(scale: 1.01, centerMoveX: 120, tuning: panTuned)?.mode == .zoom)
    var zoomTuned = CameraMotionBlurTuning.standard
    zoomTuned.zoomVelocityThreshold = 1
    #expect(analyzeBlur(scale: 1.01, centerMoveX: 1, tuning: zoomTuned)?.mode == .move)
}

@Test func blurPanExposureMatchesReferenceVector() {
    let r = analyzeBlur(scale: 1, centerMoveX: 120, centerMoveY: 24)
    #expect(r?.moveBlurVelocity == SIMD2<Double>(180, 36), "amount .5 x pan shutter x3 x delta (120,24)")
    #expect(abs((r?.moveBlurOffset ?? 0) - (-hypot(180.0, 36.0) / 32)) < 1e-9)
    var doubled = CameraMotionBlurTuning.standard
    doubled.maxDirectionalBlurPx = CameraMotionBlurTuning.standard.maxDirectionalBlurPx * 2
    let c = analyzeBlur(scale: 1, centerMoveX: 120, centerMoveY: 24, tuning: doubled)
    #expect(c?.moveBlurVelocity == SIMD2<Double>(360, 72))
}

@Test func blurClearsWhenNeitherMotionActive() {
    let r = analyzeBlur(scale: 1, centerMoveX: 0)
    #expect(r?.mode == nil)
    #expect(r?.moveBlurVelocity == SIMD2<Double>.zero)
    #expect(r?.zoomStrength == 0)
    #expect(r?.moveBlurOffset == 0)
}

@Test func blurDiscontinuityAndDisabledAmountReturnNil() {
    for dt in [0.0, -1.0, 0.1001, 0.5, Double.nan, Double.infinity] {
        #expect(analyzeBlur(scale: 1, centerMoveX: 120, dt: dt) == nil, "dt \(dt) is a discontinuity")
    }
    #expect(analyzeBlur(scale: 1, centerMoveX: 120, dt: 0.1) != nil, "dt=100ms boundary is continuous")
    for amount in [0.0, -1.0, Double.nan] {
        #expect(analyzeBlur(scale: 1, centerMoveX: 120, amount: amount) == nil)
    }
}

@Test func blurSubThresholdMagnitudeIsZeroed() {
    // Tiny pan: below MIN_DIRECTIONAL_BLUR_MAGNITUDE (0.01) after scaling.
    let d = CameraMotionBlur.directionalBlur(delta: SIMD2<Double>(0.001, 0), amount: 0.5, deltaSeconds: 1.0 / 60)
    #expect(d.velocity == SIMD2<Double>.zero && d.magnitude == 0 && d.offset == 0)
    #expect(CameraMotionBlur.kernelSize == 13)
    let big = CameraMotionBlur.directionalBlur(delta: SIMD2<Double>(120, 24), amount: 0.5, deltaSeconds: 1.0 / 60)
    #expect(big.velocity == SIMD2<Double>(60, 12)) // amount x fpsScale(1) x multiplier(1)
    #expect(abs(big.offset - (-hypot(60.0, 12.0) / 32)) < 1e-12)
}

@Test func blurZoomStrengthSymmetricInAndOut() {
    let zin = analyzeBlur(scale: 1.01, centerMoveX: 4, centerMoveY: 3)
    let zout = analyzeBlur(scale: 0.99, centerMoveX: -4, centerMoveY: -3)
    #expect(zin?.mode == .zoom && zout?.mode == .zoom)
    #expect(abs((zin?.zoomStrength ?? -1) - (zout?.zoomStrength ?? -2)) < 1e-12)
}

@Test func blurQuadGeometryMatchesTransform() {
    let q = CameraMotionBlur.quad(baseMask: blurMask, transform: CameraTransform(scale: 2, x: 10, y: 20))
    #expect(q.center == SIMD2<Double>(810, 620))
    #expect(q.size == SIMD2<Double>(1600, 1200))
    #expect(abs(q.diagonal - hypot(1600.0, 1200.0)) < 1e-9)
    #expect(q.corners.count == 4 && q.corners[0] == SIMD2<Double>(10, 20))
}
