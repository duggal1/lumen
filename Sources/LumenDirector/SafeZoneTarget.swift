import Foundation

/// Pure target policy, separate from the existing 480 Hz motion solver.
/// Shift only the amount needed to contain a visible subject inside its zone.
enum SafeZoneTarget {
    static func update(held: SIMD2<Double>, subject: SIMD2<Double>, halfZone: SIMD2<Double>) -> SIMD2<Double> {
        guard held.x.isFinite, held.y.isFinite, subject.x.isFinite, subject.y.isFinite,
              halfZone.x.isFinite, halfZone.y.isFinite, halfZone.x >= 0, halfZone.y >= 0 else { return held }
        let lower = subject - halfZone, upper = subject + halfZone
        return SIMD2(min(max(held.x, lower.x), upper.x), min(max(held.y, lower.y), upper.y))
    }
}
