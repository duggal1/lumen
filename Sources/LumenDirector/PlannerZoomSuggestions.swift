import Foundation
import LumenCore
import LumenProject

/// Click-cluster zoom suggestion engine: a clean-room Swift port of the
/// behaviour in Recordly's `zoomSuggestionUtils.ts` (Recordly HEAD
/// 36747d7ab60585644a2ef4215904d98537865e9f, AGPL-3.0 — formulas,
/// constants and behaviour reimplemented here; no Recordly source text
/// copied, per plan §2.2 clean-room posture).
///
/// Behaviour ported:
/// - Only explicit click candidates are ever used. Dwell/hover heuristics
///   are not inputs here, so hover alone can never produce a suggestion.
/// - Consecutive clicks merge into one cluster while the gap from the
///   previous click's RELEASE is <= 2500 ms (`clickClusterMergeGap`).
/// - Block lead-in is `max(1000 ms, entry)`; the block holds until
///   `max(lastClick + hold, release)` and exits `exit` after that.
/// - Candidates are projected per clip region (source -> timeline with
///   clip speed) before clustering; a click entirely outside a kept
///   source interval produces nothing for that clip (never snapped).
/// - Reserved spans (already-owned timeline, e.g. manual zooms): a
///   cluster whose whole hold overlaps a reserved span is dropped;
///   surviving blocks are clamped to reserved edges and leave the next
///   cluster its full lead-in.
/// - Honest statuses: `noTelemetry` / `noInteractions` / `noSlots`
///   instead of fabricated suggestions.
///
/// Deliberate divergences from Recordly (also in Docs/PORTING-FROM-RECORDLY.md):
/// - Time is seconds (Double), quantized to milliseconds at block edges
///   exactly where Recordly floors/ceils millisecond integers.
/// - Recordly press intervals treat a known held button with no release
///   as held to recording end. Lumen's event stream always carries a
///   button id, so that rule would turn every legacy pulse click into a
///   hold-to-end zoom; the Lumen adapter therefore only extends a press
///   to a real paired release (see Planner.swift). The engine itself is
///   agnostic: callers pass each press's release explicitly.
/// - Optional spatial split: Recordly clusters are spatial-blind. Lumen's
///   planner passes a split distance so a rapid distant click re-aims
///   instead of being absorbed (plan §5.3: exceed the click-only floor).
public enum ZoomSuggestionStatus: String, Sendable, Equatable {
    case ok
    case noTelemetry = "no-telemetry"
    case noInteractions = "no-interactions"
    case noSlots = "no-slots"
}

/// One explicit press, in SOURCE seconds with normalized source focus.
public struct ZoomSuggestionClick: Sendable, Equatable {
    public var center: Double
    public var release: Double
    public var focusX: Double
    public var focusY: Double
    public var strength: Double
    public init(center: Double, release: Double, focusX: Double, focusY: Double, strength: Double = 900) {
        self.center = center; self.release = release
        self.focusX = focusX; self.focusY = focusY; self.strength = strength
    }
}

/// Timeline placement of one kept source interval (Recordly ClipRegion).
public struct ZoomSuggestionClip: Sendable, Equatable {
    public var timelineStart: Double
    public var timelineEnd: Double
    public var sourceStart: Double
    public var sourceEnd: Double
    public var speed: Double
    public init(timelineStart: Double, timelineEnd: Double, sourceStart: Double, sourceEnd: Double, speed: Double = 1) {
        self.timelineStart = timelineStart; self.timelineEnd = timelineEnd
        self.sourceStart = sourceStart; self.sourceEnd = sourceEnd; self.speed = speed
    }
}

public struct ZoomSuggestion: Sendable, Equatable {
    /// Block bounds on the (edited) timeline, seconds.
    public var start: Double
    public var end: Double
    /// Normalized source focus of the cluster's strongest click.
    public var focusX: Double
    public var focusY: Double
    /// Cluster provenance on the timeline clock.
    public var firstClick: Double
    public var lastClick: Double
    public var release: Double
    /// Strongest click in source seconds (planner maps these back to
    /// segment/event time; nil only for already-projected inputs).
    public var strongestSourceCenter: Double?
    public var strongestSourceRelease: Double?
    public init(start: Double, end: Double, focusX: Double, focusY: Double,
                firstClick: Double, lastClick: Double, release: Double,
                strongestSourceCenter: Double? = nil, strongestSourceRelease: Double? = nil) {
        self.start = start; self.end = end; self.focusX = focusX; self.focusY = focusY
        self.firstClick = firstClick; self.lastClick = lastClick; self.release = release
        self.strongestSourceCenter = strongestSourceCenter
        self.strongestSourceRelease = strongestSourceRelease
    }
}

public struct ZoomSuggestionResult: Sendable, Equatable {
    public var status: ZoomSuggestionStatus
    public var suggestions: [ZoomSuggestion]
    public init(status: ZoomSuggestionStatus, suggestions: [ZoomSuggestion] = []) {
        self.status = status; self.suggestions = suggestions
    }
}

public enum ZoomSuggestionEngine {
    /// Recordly `CLICK_CLUSTER_MERGE_GAP_MS`.
    public static let clickClusterMergeGap: Double = 2.5
    /// Recordly `AUTO_ZOOM_LEAD_IN_MS` (floor for block lead-in).
    public static let autoZoomLeadInFloor: Double = 1.0

    private struct Projected {
        var center: Double, release: Double
        var focusX: Double, focusY: Double, strength: Double
        var sourceCenter: Double, sourceRelease: Double
    }

    private static func floorMs(_ v: Double) -> Double { (v * 1000).rounded(.down) / 1000 }
    private static func ceilMs(_ v: Double) -> Double { (v * 1000).rounded(.up) / 1000 }

    /// Project one source-time click into a clip's timeline placement.
    /// Returns nil when the click (incl. its release) lies entirely
    /// outside the kept source interval — such a click must never be
    /// snapped onto the clip. Mirrors Recordly's boundary rules.
    public static func project(_ click: ZoomSuggestionClick, into clip: ZoomSuggestionClip) -> ZoomSuggestionClick? {
        guard click.center.isFinite, click.release.isFinite,
              clip.sourceStart.isFinite, clip.sourceEnd.isFinite, clip.sourceEnd > clip.sourceStart else { return nil }
        let release = max(click.release, click.center)
        if click.center >= clip.sourceEnd || release < clip.sourceStart ||
            (release == clip.sourceStart && click.center < clip.sourceStart) { return nil }
        let speed = (clip.speed.isFinite && clip.speed > 0) ? clip.speed : 1
        let center = clip.timelineStart + (max(click.center, clip.sourceStart) - clip.sourceStart) / speed
        let end = clip.timelineStart + (min(release, clip.sourceEnd) - clip.sourceStart) / speed
        return ZoomSuggestionClick(center: center, release: end,
                                   focusX: click.focusX, focusY: click.focusY, strength: click.strength)
    }

    /// Build suggestions.
    /// - clicks: explicit presses in SOURCE seconds. Empty clips means
    ///   identity placement over `[0, totalTimeline]`.
    /// - telemetrySampleCount / singleNonClickSample: telemetry honesty
    ///   inputs mirroring Recordly's no-telemetry rules (0 samples, or a
    ///   lone non-click sample, is `noTelemetry`, never a guess).
    /// - entry/hold/exit: presentation timing in seconds. Effective
    ///   lead-in is `max(autoZoomLeadInFloor, entry)`.
    /// - spatialSplit: optional normalized focus distance; a click farther
    ///   than this from the previous click in its cluster starts a new
    ///   cluster even inside the time gap (Lumen planner only; nil is
    ///   Recordly-faithful spatial-blind clustering).
    public static func suggest(
        clicks: [ZoomSuggestionClick],
        clips: [ZoomSuggestionClip] = [],
        totalTimeline: Double,
        reservedSpans: [(start: Double, end: Double)] = [],
        entry: Double = 0, hold: Double = 0.2, exit: Double = 0.286,
        telemetrySampleCount: Int? = nil,
        singleNonClickSample: Bool = false,
        spatialSplit: Double? = nil
    ) -> ZoomSuggestionResult {
        guard totalTimeline.isFinite, totalTimeline > 0 else { return ZoomSuggestionResult(status: .noSlots) }
        let samples = telemetrySampleCount ?? clicks.count
        if samples <= 0 { return ZoomSuggestionResult(status: .noTelemetry) }
        if samples == 1 && singleNonClickSample { return ZoomSuggestionResult(status: .noTelemetry) }
        let finiteClicks = clicks.filter {
            $0.center.isFinite && $0.release.isFinite && $0.focusX.isFinite && $0.focusY.isFinite &&
            $0.focusX >= -0.25 && $0.focusX <= 1.25 && $0.focusY >= -0.25 && $0.focusY <= 1.25
        }
        if finiteClicks.isEmpty { return ZoomSuggestionResult(status: .noInteractions) }

        // Groups: one per clip placement (identity when no clips given).
        struct Group { var projected: [Projected]; var start: Double; var end: Double }
        let placements: [ZoomSuggestionClip] = clips.isEmpty
            ? [ZoomSuggestionClip(timelineStart: 0, timelineEnd: totalTimeline, sourceStart: 0, sourceEnd: totalTimeline)]
            : clips.sorted { $0.timelineStart < $1.timelineStart }
        var groups: [Group] = []
        for clip in placements {
            var projected: [Projected] = []
            for click in finiteClicks {
                guard let p = project(click, into: clip) else { continue }
                projected.append(Projected(center: p.center, release: max(p.release, p.center),
                                           focusX: p.focusX, focusY: p.focusY, strength: p.strength,
                                           sourceCenter: click.center, sourceRelease: max(click.release, click.center)))
            }
            groups.append(Group(projected: projected,
                                start: max(0, clip.timelineStart.isFinite ? clip.timelineStart : 0),
                                end: min(totalTimeline, clip.timelineEnd.isFinite ? clip.timelineEnd : totalTimeline)))
        }
        if !groups.contains(where: { !$0.projected.isEmpty }) {
            return ZoomSuggestionResult(status: .noInteractions)
        }

        let entryS = (entry.isFinite && entry > 0) ? entry : 0
        let leadIn = max(autoZoomLeadInFloor, entryS)
        let holdS = (hold.isFinite && hold >= 0) ? hold : 0
        let exitS = (exit.isFinite && exit >= 0) ? exit : 0
        let reserved = reservedSpans.filter { $0.start.isFinite && $0.end.isFinite && $0.end > $0.start }

        var suggestions: [ZoomSuggestion] = []
        for group in groups {
            // Cluster (Recordly buildClickClusters + optional spatial split).
            struct Cluster {
                var first: Double, last: Double, release: Double
                var strongest: Projected
                var lastFocusX: Double, lastFocusY: Double
            }
            var clusters: [Cluster] = []
            for click in group.projected.sorted(by: { $0.center < $1.center }) {
                let release = max(click.release, click.center)
                var splitForSpace = false
                if let spatialSplit, let open = clusters.last {
                    splitForSpace = hypot(click.focusX - open.lastFocusX, click.focusY - open.lastFocusY) > spatialSplit
                }
                if let open = clusters.last, !splitForSpace, click.center - open.release <= clickClusterMergeGap {
                    clusters[clusters.count - 1].last = click.center
                    clusters[clusters.count - 1].release = max(open.release, release)
                    clusters[clusters.count - 1].lastFocusX = click.focusX
                    clusters[clusters.count - 1].lastFocusY = click.focusY
                    if click.strength > open.strongest.strength {
                        clusters[clusters.count - 1].strongest = click
                    }
                } else {
                    clusters.append(Cluster(first: click.center, last: click.center, release: release,
                                            strongest: click, lastFocusX: click.focusX, lastFocusY: click.focusY))
                }
            }
            // Reserved-span avoidance, cluster level: any overlap of the
            // whole hold [first, release] with a reserved span drops it.
            clusters = clusters.filter { cluster in
                !reserved.contains { cluster.first < $0.end && cluster.release >= $0.start }
            }
            for (index, cluster) in clusters.enumerated() {
                let holdUntil = max(cluster.last + holdS, cluster.release)
                var start = max(group.start, floorMs(cluster.first - leadIn), suggestions.last?.end ?? 0)
                var end = min(group.end, ceilMs(holdUntil + exitS))
                for span in reserved {
                    if span.end <= cluster.first { start = max(start, span.end) }
                    if span.start > cluster.release { end = min(end, span.start) }
                }
                if index + 1 < clusters.count {
                    let nextFirst = clusters[index + 1].first
                    end = min(end, max(cluster.release, floorMs(nextFirst - leadIn)))
                }
                start = ceilMs(start)
                end = floorMs(end)
                guard end > start else { continue }
                suggestions.append(ZoomSuggestion(
                    start: start, end: end,
                    focusX: cluster.strongest.focusX, focusY: cluster.strongest.focusY,
                    firstClick: cluster.first, lastClick: cluster.last, release: cluster.release,
                    strongestSourceCenter: cluster.strongest.sourceCenter,
                    strongestSourceRelease: cluster.strongest.sourceRelease))
            }
        }
        suggestions.sort { $0.start < $1.start }
        guard !suggestions.isEmpty else { return ZoomSuggestionResult(status: .noSlots) }
        return ZoomSuggestionResult(status: .ok, suggestions: suggestions)
    }
}
