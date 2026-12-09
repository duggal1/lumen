import Foundation

/// Directional camera motion-blur ANALYSIS, reimplemented from the reference
/// formulas in Recordly's `cameraMotionBlur.ts` / `zoomTransform.ts`
/// (see Docs/PORTING-FROM-RECORDLY.md). Pure value math: given the transform
/// quad before/after one output step and the step duration, it classifies the
/// step as pan ("move") or zoom, derives the directional blur velocity/offset
/// for pans, and the radial zoom-blur strength/centre for zooms.
///
/// Discontinuity law (reference `applyZoomTransform`): dt <= 0, dt > 100 ms,
/// non-finite dt, or a non-positive/non-finite amount returns nil — blur is
/// never invented across a seek or a dropped frame.
///
/// Not yet consumed by `Renderer`: Lumen's shutter already accumulates true
/// sub-frame renders sized by `travelPx` in `sampleCount`, which covers the
/// perceptual blur without a filter pass. This analysis is the ready-made
/// input for a future radial/directional filter term (pan shutter x3, zoom
/// shutter x4, kernel 13, offset -magnitude/32) if perceptual review wants
/// filter blur on top of sub-frame accumulation. Follow-up spec: PR for
/// agent/a02/springs-camera-port.
public struct CameraMotionBlurTuning: Sendable, Equatable {
    public var panVelocityThreshold: Double
    public var zoomVelocityThreshold: Double
    public var maxDirectionalBlurPx: Double
    public var maxRadialBlurStrength: Double
    public init(panVelocityThreshold: Double = 0, zoomVelocityThreshold: Double = 0,
                maxDirectionalBlurPx: Double = 41.8, maxRadialBlurStrength: Double = 1) {
        self.panVelocityThreshold = panVelocityThreshold
        self.zoomVelocityThreshold = zoomVelocityThreshold
        self.maxDirectionalBlurPx = maxDirectionalBlurPx
        self.maxRadialBlurStrength = maxRadialBlurStrength
    }
    /// Reference defaults (thresholds 0 = any motion active, 41.8 px, 1.0).
    public static let standard = CameraMotionBlurTuning()
    /// Denominator defaults the reference ratios are taken against.
    static let referenceMaxDirectionalBlurPx = 41.8
    static let referenceMaxRadialBlurStrength = 1.0
}

/// A camera transform as the reference applies it: scale about the mask origin
/// plus translation, in stage pixels.
public struct CameraTransform: Sendable, Equatable {
    public var scale: Double
    public var x: Double
    public var y: Double
    public init(scale: Double, x: Double, y: Double) {
        self.scale = scale; self.x = x; self.y = y
    }
}

/// The stage-space quad of the source mask under a camera transform.
public struct CameraTransformQuad: Sendable, Equatable {
    public var center: SIMD2<Double>
    public var corners: [SIMD2<Double>] // TL, TR, BR, BL
    public var diagonal: Double
    public var size: SIMD2<Double>
    public init(center: SIMD2<Double>, corners: [SIMD2<Double>], diagonal: Double, size: SIMD2<Double>) {
        self.center = center; self.corners = corners; self.diagonal = diagonal; self.size = size
    }
}

public struct CameraMotionBlurAnalysis: Sendable, Equatable {
    public enum Mode: Sendable, Equatable { case move, zoom }
    public var mode: Mode?
    public var moveVelocity: SIMD2<Double>
    public var moveBlurVelocity: SIMD2<Double>
    public var moveBlurOffset: Double
    public var zoomCenter: SIMD2<Double>
    public var zoomStrength: Double
    public init(mode: Mode?, moveVelocity: SIMD2<Double>, moveBlurVelocity: SIMD2<Double>,
                moveBlurOffset: Double, zoomCenter: SIMD2<Double>, zoomStrength: Double) {
        self.mode = mode
        self.moveVelocity = moveVelocity
        self.moveBlurVelocity = moveBlurVelocity
        self.moveBlurOffset = moveBlurOffset
        self.zoomCenter = zoomCenter
        self.zoomStrength = zoomStrength
    }
}

public enum CameraMotionBlur {
    public static let kernelSize = 13
    static let minMagnitude = 0.01
    static let offsetDivisor = 32.0
    static let panShutterMultiplier = 3.0
    static let zoomShutterMultiplier = 4.0
    /// Steps longer than this are discontinuities: no blur is derived.
    public static let maxStepSeconds = 0.1

    public static func quad(baseMask: PxRect, transform: CameraTransform) -> CameraTransformQuad {
        let s = transform.scale
        let tl = SIMD2<Double>(transform.x + baseMask.x * s, transform.y + baseMask.y * s)
        let tr = SIMD2<Double>(transform.x + (baseMask.x + baseMask.w) * s, transform.y + baseMask.y * s)
        let br = SIMD2<Double>(transform.x + (baseMask.x + baseMask.w) * s,
                               transform.y + (baseMask.y + baseMask.h) * s)
        let bl = SIMD2<Double>(transform.x + baseMask.x * s, transform.y + (baseMask.y + baseMask.h) * s)
        return CameraTransformQuad(
            center: SIMD2<Double>((tl.x + br.x) * 0.5, (tl.y + br.y) * 0.5),
            corners: [tl, tr, br, bl],
            diagonal: hypot(br.x - tl.x, br.y - tl.y),
            size: SIMD2<Double>(hypot(tr.x - tl.x, tr.y - tl.y), hypot(bl.x - tl.x, bl.y - tl.y)))
    }

    /// Reference `resolveFpsScale`: exposure normalised to 60 fps, dt floored
    /// at 1/240 s.
    static func fpsScale(deltaSeconds dt: Double) -> Double {
        (1 / max(dt, 1.0 / 240)) / 60
    }

    /// Reference `computeDirectionalMotionBlur`: velocity = delta * amount *
    /// fpsScale * strengthMultiplier, zeroed below magnitude 0.01; offset is
    /// -magnitude/32 when active.
    public static func directionalBlur(delta: SIMD2<Double>, amount: Double, deltaSeconds: Double,
                                       strengthMultiplier: Double = 1)
        -> (velocity: SIMD2<Double>, magnitude: Double, offset: Double) {
        let scale = amount * fpsScale(deltaSeconds: deltaSeconds) * strengthMultiplier
        let velocity = delta * scale
        let magnitude = hypot(velocity.x, velocity.y)
        guard magnitude >= minMagnitude else { return (.zero, 0, 0) }
        return (velocity, magnitude, -magnitude / offsetDivisor)
    }

    /// Reference `analyzeCameraStep`, with the discontinuity gate of
    /// `applyZoomTransform` folded in (nil = reset/no blur).
    public static func analyze(previous: CameraTransformQuad, current: CameraTransformQuad,
                               stageSize: SIMD2<Double>, amount: Double,
                               tuning: CameraMotionBlurTuning = .standard,
                               deltaSeconds: Double) -> CameraMotionBlurAnalysis? {
        guard deltaSeconds.isFinite, deltaSeconds > 0, deltaSeconds <= maxStepSeconds,
              amount.isFinite, amount > 0,
              previous.center.x.isFinite, previous.center.y.isFinite,
              current.center.x.isFinite, current.center.y.isFinite,
              previous.diagonal.isFinite, current.diagonal.isFinite,
              previous.corners.count == 4, current.corners.count == 4,
              previous.corners.allSatisfy({ $0.x.isFinite && $0.y.isFinite }),
              current.corners.allSatisfy({ $0.x.isFinite && $0.y.isFinite })
        else { return nil }

        let moveDelta = current.center - previous.center
        let sizeDelta = SIMD2<Double>(abs(current.size.x - previous.size.x),
                                      abs(current.size.y - previous.size.y))
        let moveDistance = hypot(moveDelta.x, moveDelta.y)
        let zoomDistance = hypot(sizeDelta.x, sizeDelta.y)
        let dt = max(deltaSeconds, 0.0001)
        let moveVelocity = moveDistance / dt
        let zoomVelocity = abs(log(max(current.diagonal, 0.0001) / max(previous.diagonal, 0.0001))) / dt
        let moveActive = moveDistance > 0.001 && moveVelocity > tuning.panVelocityThreshold
        let zoomActive = zoomDistance > 0.001 && zoomVelocity > tuning.zoomVelocityThreshold
        let mode: CameraMotionBlurAnalysis.Mode? =
            (!moveActive && !zoomActive) ? nil
            : (zoomActive && (!moveActive || zoomDistance > moveDistance)) ? .zoom : .move

        let fps = fpsScale(deltaSeconds: deltaSeconds)
        let directional = directionalBlur(
            delta: moveDelta, amount: amount, deltaSeconds: deltaSeconds,
            strengthMultiplier: panShutterMultiplier
                * (tuning.maxDirectionalBlurPx / CameraMotionBlurTuning.referenceMaxDirectionalBlurPx))
        let zoomBlurScale = amount * fps * zoomShutterMultiplier
            * (tuning.maxRadialBlurStrength / CameraMotionBlurTuning.referenceMaxRadialBlurStrength)
        let zoomStrength: Double = mode == .zoom
            ? abs(1 - current.diagonal / max(previous.diagonal, 0.0001)) * zoomBlurScale
            : 0

        return CameraMotionBlurAnalysis(
            mode: mode,
            moveVelocity: moveDelta,
            moveBlurVelocity: mode == .move ? directional.velocity : .zero,
            moveBlurOffset: mode == .move ? directional.offset : 0,
            zoomCenter: inferZoomCenter(previous: previous, current: current, stageSize: stageSize),
            zoomStrength: zoomStrength)
    }

    /// First intersection of corner-motion lines (the fixed point of the
    /// zoom), clamped to one stage beyond the edges; falls back to the
    /// current centre. No meaningful change returns the previous centre.
    private static func inferZoomCenter(previous: CameraTransformQuad, current: CameraTransformQuad,
                                        stageSize: SIMD2<Double>) -> SIMD2<Double> {
        let meaningful = abs(current.center.x - previous.center.x) > 0.001
            || abs(current.center.y - previous.center.y) > 0.001
            || abs(current.diagonal - previous.diagonal) > 0.001
        guard meaningful else { return previous.center }
        var segments: [(start: SIMD2<Double>, end: SIMD2<Double>)] = []
        for i in 0..<4 {
            let start = previous.corners[i], end = current.corners[i]
            if hypot(end.x - start.x, end.y - start.y) >= 0.5 { segments.append((start, end)) }
        }
        for i in segments.indices {
            for j in (i + 1)..<segments.count {
                if let p = intersect(segments[i].start, segments[i].end, segments[j].start, segments[j].end) {
                    return SIMD2<Double>(min(max(p.x, -stageSize.x), stageSize.x * 2),
                                         min(max(p.y, -stageSize.y), stageSize.y * 2))
                }
            }
        }
        return current.center
    }

    private static func intersect(_ aStart: SIMD2<Double>, _ aEnd: SIMD2<Double>,
                                  _ bStart: SIMD2<Double>, _ bEnd: SIMD2<Double>) -> SIMD2<Double>? {
        let aDelta = aEnd - aStart, bDelta = bEnd - bStart
        let denominator = aDelta.x * bDelta.y - aDelta.y * bDelta.x
        guard abs(denominator) >= 0.0001 else { return nil }
        let origin = bStart - aStart
        let t = (origin.x * bDelta.y - origin.y * bDelta.x) / denominator
        return aStart + aDelta * t
    }
}
