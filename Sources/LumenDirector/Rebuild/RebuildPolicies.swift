import Foundation
import LumenCore
import LumenProject

// MARK: - Cross-stage policies (plan.md §5.2 zero-float law, §5.4 user supremacy)
//
// These two policies are the laws every rebuilt stage must obey, stated
// once as pure functions so they can be contract-tested without a solver.
// They are specifications with reference implementations: when a stage
// adopts the Rebuild interfaces it calls these (or proves equivalence in
// its characterisation tests) instead of re-deriving its own constants.
// Constants mirror the values already locked in by tests today:
// press snap Cursor.swift:171, stationary freeze Cursor.swift:204-211.

public enum SettlePolicy {
    /// Press-spring snap-to-rest thresholds (Cursor.swift:171).
    public static let pressPositionEpsilon = 1e-3
    public static let pressVelocityEpsilon = 1e-2
    /// Stationary-pointer freeze epsilon, px per axis (Cursor.swift:206).
    public static let stationaryEpsilon = 1e-6

    /// Snap-to-rest (§5.2): inside both epsilons the value becomes the
    /// target EXACTLY and velocity becomes exactly 0 — no asymptotic
    /// tail, no limit-cycle hunting. Outside, or on any non-finite
    /// input, the pair is returned unchanged (callers own NaN policy;
    /// this law never invents a position).
    public static func snapToRest(value: Double, velocity: Double, target: Double) -> (value: Double, velocity: Double) {
        guard value.isFinite, velocity.isFinite, target.isFinite else { return (value, velocity) }
        if abs(value - target) <= pressPositionEpsilon, abs(velocity) <= pressVelocityEpsilon {
            return (target, 0.0)
        }
        return (value, velocity)
    }

    /// Stationary freeze, scalar form: a sample within epsilon of the
    /// anchor becomes the anchor bit-exactly (§5.2: rendered cursor
    /// displacement exactly 0.0 px for a stationary pointer).
    public static func frozenOrAnchor(value: Double, anchor: Double) -> Double {
        guard value.isFinite, anchor.isFinite else { return value }
        return abs(value - anchor) <= stationaryEpsilon ? anchor : value
    }

    /// Stationary freeze, per-axis form (both axes must be within
    /// epsilon for the anchor to be returned bit-exactly).
    public static func frozenOrAnchor(position: SIMD2<Double>, anchor: SIMD2<Double>) -> SIMD2<Double> {
        guard position.x.isFinite, position.y.isFinite, anchor.x.isFinite, anchor.y.isFinite else { return position }
        if abs(position.x - anchor.x) <= stationaryEpsilon, abs(position.y - anchor.y) <= stationaryEpsilon {
            return anchor
        }
        return position
    }
}

/// User supremacy (§5.4): manual zooms are ground truth. Auto-direction
/// never fights, resurrects, or silently re-times a user decision.
/// Reference implementation of the merge currently inline at
/// Director.swift:258-275 and Director.swift:174-182.
public enum UserOverridePolicy {
    /// Spans the planner must avoid: the manual segments' [min,max] ranges.
    public static func avoidRanges(manual: [ZoomSegment]) -> [ClosedRange<Double>] {
        manual.map { min($0.start, $0.end)...max($0.start, $0.end) }
    }

    /// Merge planner output into the user's segment list.
    /// - Manual segments survive VERBATIM (same id, scale, focus, times).
    /// - Auto segments whose id the user deleted (`suppressedAutoIDs`,
    ///   `Timeline.suppressedAuto` uuidStrings) never reappear.
    /// - An auto segment colliding with a manual id loses (manual wins);
    ///   duplicate auto ids keep the first in deterministic order.
    /// - Output is sorted by (start, id) so equal inputs always produce
    ///   equal outputs regardless of planner emission order.
    public static func merge(manual: [ZoomSegment], auto: [ZoomSegment],
                             suppressedIDs: Set<String>) -> [ZoomSegment] {
        var seen = Set(manual.map(\.id))
        var out = manual
        let orderedAuto = auto.sorted {
            ($0.start, $0.id.uuidString) < ($1.start, $1.id.uuidString)
        }
        for segment in orderedAuto {
            guard !suppressedIDs.contains(segment.id.uuidString), !seen.contains(segment.id) else { continue }
            seen.insert(segment.id)
            out.append(segment)
        }
        return out.sorted {
            ($0.start, $0.id.uuidString) < ($1.start, $1.id.uuidString)
        }
    }
}
