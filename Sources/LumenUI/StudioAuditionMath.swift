import Foundation

/// Pure presentation math. Preview gain never mutates project audio.
enum StudioAuditionMath {
    static func volume(db: Double) -> Float {
        guard db.isFinite else { return 0 }
        return Float(pow(10, min(max(db, -80), 0) / 20))
    }
    static func fraction(time: Double, duration: Double) -> Double {
        guard time.isFinite, duration.isFinite, duration > 0 else { return 0 }
        return min(max(time / duration, 0), 1)
    }
}
