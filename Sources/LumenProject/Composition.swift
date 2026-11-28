import Foundation
import LumenCore

/// A span of wall-clock time that was deliberately not recorded.
///
/// Paused spans are kept in SOURCE seconds (the same clock as the captured
/// screen track). On stop they become ordinary cuts, so every downstream stage
/// — Director, TimeMap, audio, export — reuses the cut machinery instead of
/// inventing a second timeline concept.
public struct PauseInterval: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var start: Double, end: Double
    public init(id: UUID = UUID(), start: Double, end: Double) {
        self.id = id; self.start = start; self.end = end
    }
    public var duration: Double { max(end - start, 0) }
}

/// An imported video placed after the recording on the shared output timeline.
///
/// The primary recording keeps using `TimeMap` (cuts, trims, speed ramps). An
/// imported clip is addressed in OUTPUT seconds and contributes `duration`
/// seconds of footage starting at `start`. This keeps one unambiguous timeline
/// and lets the renderer compose both with the same `FrameState`.
///
/// Editing-layer rule: the magnetic main lane orders `clips` by OUTPUT `start`
/// and keeps them gapless. A split is a logical boundary inside a contiguous
/// source range, not a material edit — it never trims the underlying file and
/// never resets camera/cursor state.
public struct TimelineClip: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var path: String
    public var name: String
    /// Seconds into the imported file where this clip begins.
    public var inPoint: Double
    /// Seconds of the imported file used.
    public var duration: Double
    /// OUTPUT seconds where this clip begins.
    public var start: Double
    /// Pixel size of the imported file, probed once at import time.
    public var width: Int, height: Int
    public init(id: UUID = UUID(), path: String, name: String = "", inPoint: Double = 0,
                duration: Double, start: Double, width: Int = 1920, height: Int = 1080) {
        self.id = id; self.path = path; self.name = name
        // NaN survives `max`, so reject non-finite geometry explicitly. One
        // bad imported clip must never poison the timeline's time map.
        self.inPoint = inPoint.isFinite ? max(inPoint, 0) : 0
        self.duration = duration.isFinite ? max(duration, 0.01) : 0.01
        self.start = start.isFinite ? max(start, 0) : 0
        self.width = max(width, 2); self.height = max(height, 2)
    }
    public var end: Double { start + duration }
    public func contains(output t: Double) -> Bool { t >= start && t < end }
    /// Output seconds -> seconds inside the imported file.
    public func sourceTime(atOutput t: Double) -> Double { inPoint + max(min(t - start, duration), 0) }
    public var url: URL { URL(fileURLWithPath: path) }

    /// Two clips are contiguous when the second starts exactly where the first
    /// ends, they share the same file, and their inPoints continue without a
    /// gap or overlap. Join only succeeds on this predicate.
    public func isContiguous(with other: TimelineClip) -> Bool {
        guard path == other.path else { return false }
        let eps = 0.001
        return abs(end - other.start) < eps && abs(other.inPoint - (inPoint + duration)) < eps
    }
}

extension Array where Element == TimelineClip {
    /// Magnetic normalize: sort by output start and close gaps by rippling
    /// later clips left so `clips[i].start == clips[i-1].end`.
    /// The first clip keeps its start (recording-end == after-recording
    /// annexed clips stay put; lane clips at 0 stay put).
    mutating func magneticNormalize() {
        // Keep sort stable w.r.t. insertion order for equal starts: Swift sort
        // is stable, so only the start value rewrites the order.
        sort { $0.start < $1.start }
        guard !isEmpty else { return }
        var cursor = self[0].start
        for i in indices {
            self[i].start = cursor
            cursor += self[i].duration
        }
    }

    /// Close gaps without re-sorting. Reordering is an explicit user decision
    /// about array order; sorting by the stale `start` values would silently
    /// undo it.
    mutating func magneticNormalizeInPlace(start laneStart: Double? = nil) {
        guard !isEmpty else { return }
        var cursor = laneStart ?? self[0].start
        for i in indices {
            self[i].start = cursor
            cursor += self[i].duration
        }
    }

    /// Snap a candidate start to the nearest clip edge when within `eps`.
    func snappedStart(_ start: Double, eps: Double = 0.05) -> Double {
        var best = start, bestDelta = eps
        for clip in self {
            for edge in [clip.start, clip.end] {
                let d = abs(edge - start)
                if d < bestDelta { bestDelta = d; best = edge }
            }
        }
        return best
    }
}

/// Crash-recovery journal written while a recording is in progress. Kept tiny
/// and rewritten atomically so a crash at any point leaves a readable file.
public struct RecordingJournal: Codable, Sendable {
    public var schemaVersion = 1
    public var started: Date
    public var updated: Date
    public var source: SourceInfo
    public var fps: Double
    public var mic: Bool, system: Bool, webcam: Bool
    public var pauseIntervals: [PauseInterval]
    /// Engine seconds of the last frame accepted by the writer.
    public var lastFramePTS: Double
    public var firstFramePTS: Double?
    public var droppedFrames: Int
    /// Area-recording crop configuration in force while this take was captured.
    /// Absent on older journals (and on full-screen takes), so a crashed Area
    /// recording can rebuild the same intelligent crop instead of losing it.
    public var smartCrop: SmartCropConfig?
    /// Optional fields keep old journals readable. A new checkpoint records
    /// actual per-track origins and the calibrated event clock, never guesses.
    public var eventUnit: EventTimeUnit?
    public var micStart: Double?
    public var systemStart: Double?
    public var webcamStart: Double?
    public var extraMicrophones: [MicrophoneSourceMeta]?
    enum CodingKeys: String, CodingKey {
        case schemaVersion, started, updated, source, fps, mic, system, webcam,
             pauseIntervals, lastFramePTS, firstFramePTS, droppedFrames, smartCrop,
             eventUnit, micStart, systemStart, webcamStart, extraMicrophones
    }
    public init(started: Date = Date(), updated: Date? = nil, source: SourceInfo, fps: Double, mic: Bool, system: Bool,
                webcam: Bool, pauseIntervals: [PauseInterval] = [], lastFramePTS: Double = 0,
                firstFramePTS: Double? = nil, droppedFrames: Int = 0, smartCrop: SmartCropConfig? = nil) {
        self.started = started; self.updated = updated ?? started; self.source = source; self.fps = fps
        self.mic = mic; self.system = system; self.webcam = webcam
        self.pauseIntervals = pauseIntervals; self.lastFramePTS = lastFramePTS
        self.firstFramePTS = firstFramePTS; self.droppedFrames = droppedFrames
        self.smartCrop = smartCrop
    }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        schemaVersion = c.opt(.schemaVersion, 1)
        let decodedStart = (try? c.decode(Date.self, forKey: .started)) ?? Date()
        started = decodedStart
        updated = (try? c.decode(Date.self, forKey: .updated)) ?? decodedStart
        source = try c.decode(SourceInfo.self, forKey: .source)
        fps = c.opt(.fps, 60)
        mic = c.opt(.mic, false); system = c.opt(.system, false); webcam = c.opt(.webcam, false)
        pauseIntervals = c.opt(.pauseIntervals, [])
        lastFramePTS = c.opt(.lastFramePTS, 0)
        firstFramePTS = try? c.decodeIfPresent(Double.self, forKey: .firstFramePTS)
        droppedFrames = c.opt(.droppedFrames, 0)
        // Backward compatible: journals written before smartCrop existed decode
        // to nil and recover exactly as they did before.
        smartCrop = try? c.decodeIfPresent(SmartCropConfig.self, forKey: .smartCrop)
        eventUnit = try c.decodeIfPresent(EventTimeUnit.self, forKey: .eventUnit)
        micStart = try c.decodeIfPresent(Double.self, forKey: .micStart)
        systemStart = try c.decodeIfPresent(Double.self, forKey: .systemStart)
        webcamStart = try c.decodeIfPresent(Double.self, forKey: .webcamStart)
        extraMicrophones = try c.decodeIfPresent([MicrophoneSourceMeta].self, forKey: .extraMicrophones)
    }

    func validate() throws {
        guard schemaVersion == 1 else { throw RecoveryJournalError.unsupportedVersion(schemaVersion) }
        guard started.timeIntervalSince1970.isFinite, updated.timeIntervalSince1970.isFinite else {
            throw RecoveryJournalError.invalidValue("journal timestamps")
        }
        guard fps.isFinite, fps > 0, source.fps.isFinite, source.fps > 0,
              source.width > 0, source.height > 0, source.backingScale.isFinite,
              source.backingScale > 0, source.originX.isFinite, source.originY.isFinite,
              source.duration.isFinite else {
            throw RecoveryJournalError.invalidValue("capture format")
        }
        guard lastFramePTS.isFinite, lastFramePTS >= 0,
              firstFramePTS.map({ $0.isFinite && $0 >= 0 && $0 <= lastFramePTS }) ?? true,
              droppedFrames >= 0 else {
            throw RecoveryJournalError.invalidValue("frame checkpoint")
        }
        guard pauseIntervals.allSatisfy({ $0.start.isFinite && $0.end.isFinite && $0.end >= $0.start }) else {
            throw RecoveryJournalError.invalidValue("pause intervals")
        }
        guard [micStart, systemStart, webcamStart].compactMap({ $0 }).allSatisfy({ $0.isFinite && $0 >= 0 }),
              (extraMicrophones ?? []).allSatisfy({
                  $0.track.startHostSeconds.isFinite && $0.track.startHostSeconds >= 0 &&
                  $0.track.file.hasPrefix("mic-extra-") && $0.track.file.hasSuffix(".caf") &&
                  !$0.track.file.contains("/") && !$0.track.file.contains("\\")
              }) else { throw RecoveryJournalError.invalidValue("track origins") }
        if let roi = smartCrop?.roi {
            guard roi.origin.x.isFinite, roi.origin.y.isFinite, roi.size.width.isFinite, roi.size.height.isFinite,
                  roi.size.width >= 0, roi.size.height >= 0 else {
                throw RecoveryJournalError.invalidValue("smart crop")
            }
        }
    }
}

public enum RecoveryJournalError: LocalizedError {
    case unsupportedVersion(Int)
    case invalidValue(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedVersion(let version): "Recovery journal version \(version) is not supported."
        case .invalidValue(let field): "Recovery journal has invalid \(field)."
        }
    }
}

public extension ProjectBundle {
    /// Present for the whole life of a recording and removed only after the
    /// project file is safely written. A leftover journal is the recovery signal.
    var journalURL: URL { url.appendingPathComponent("recording.journal") }
    var journalBackupURL: URL { url.appendingPathComponent("recording.previous.journal") }
    var isUnfinished: Bool {
        FileManager.default.fileExists(atPath: journalURL.path) ||
        FileManager.default.fileExists(atPath: journalBackupURL.path)
    }

    @discardableResult
    func writeJournal(_ j: RecordingJournal) -> Result<Void, Error> {
        Result {
            try j.validate()
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(j)
            // Retain the last VALID checkpoint, not a possibly torn primary.
            // At most two tiny JSON files; never rewrite or copy the media.
            if let previous = try? Data(contentsOf: journalURL),
               let decoded = try? JSONDecoder().decode(RecordingJournal.self, from: previous),
               (try? decoded.validate()) != nil, decoded.started == j.started {
                try previous.write(to: journalBackupURL, options: .atomic)
            }
            try data.write(to: journalURL, options: .atomic)
        }
    }
    func readJournal() throws -> RecordingJournal? {
        var failure: (any Error)?
        for candidate in [journalURL, journalBackupURL] {
            guard FileManager.default.fileExists(atPath: candidate.path) else { continue }
            do {
                let journal = try JSONDecoder().decode(RecordingJournal.self, from: Data(contentsOf: candidate))
                try journal.validate()
                return journal
            } catch { if failure == nil { failure = error } }
        }
        if let failure { throw failure }
        return nil
    }
    @discardableResult
    func clearJournal() -> Result<Void, Error> {
        Result {
            // Remove the backup first. A crash between removals still leaves
            // the current checkpoint and a finalized project to reconcile.
            for candidate in [journalBackupURL, journalURL] where FileManager.default.fileExists(atPath: candidate.path) {
                try FileManager.default.removeItem(at: candidate)
            }
        }
    }

    /// Rebuilds a usable project from a crashed session. Returns nil when the
    /// bundle has no journal or the checkpoint contains no usable frames.
    @discardableResult
    func recoverFromJournal(playableScreenDuration: Double? = nil) throws -> ProjectFile? {
        guard isUnfinished else { return nil }
        if let existing = try? load(), existing.meta.source.duration.isFinite,
           existing.meta.source.duration > 0 {
            // The app supplies a real media probe. Do not clear recovery
            // evidence if the already-published project exceeds that media.
            if let playableScreenDuration {
                guard playableScreenDuration.isFinite, playableScreenDuration > 0,
                      existing.meta.source.duration <= playableScreenDuration + 0.05 else { return nil }
            }
            try clearJournal().get()
            return existing
        }
        guard let j = try readJournal() else { return nil }
        // Legacy journals allowed a zero-based media clock. New sessions
        // record the calibrated unit and must have a real source anchor.
        guard let origin = j.firstFramePTS ?? (j.eventUnit == nil ? 0 : nil) else { return nil }
        let checkpointDuration = max(j.lastFramePTS - origin, 0)
        let duration: Double
        if let playableScreenDuration {
            guard playableScreenDuration.isFinite, playableScreenDuration > 0 else { return nil }
            duration = min(playableScreenDuration, checkpointDuration)
        } else {
            duration = checkpointDuration
        }
        guard duration > 0.1 else { return nil }
        var info = j.source
        info.duration = duration
        var meta = ProjectMeta(name: url.deletingPathExtension().lastPathComponent, source: info,
                               clock: RecordingClock(originHostSeconds: origin, eventUnit: j.eventUnit ?? .machTicks))
        meta.droppedFrames = j.droppedFrames
        if j.mic, FileManager.default.fileExists(atPath: micURL.path),
           let start = j.micStart ?? (j.eventUnit == nil ? origin : nil) {
            meta.mic = TrackMeta(file: "mic.caf", startHostSeconds: start)
        }
        if j.system, FileManager.default.fileExists(atPath: systemURL.path),
           let start = j.systemStart ?? (j.eventUnit == nil ? origin : nil) {
            meta.system = TrackMeta(file: "system.caf", startHostSeconds: start)
        }
        if j.webcam, FileManager.default.fileExists(atPath: webcamURL.path),
           let start = j.webcamStart ?? (j.eventUnit == nil ? origin : nil) {
            meta.webcam = TrackMeta(file: "webcam.mov", startHostSeconds: start)
        }
        meta.additionalMicrophones = (j.extraMicrophones ?? []).filter {
            FileManager.default.fileExists(atPath: url.appendingPathComponent($0.track.file).path)
        }
        var tl = Timeline(duration: duration)
        // An Area take must come back with the same intelligent crop it was
        // recording with, not a fresh full-frame timeline.
        tl.smartCrop = j.smartCrop ?? SmartCropConfig()
        // Paused spans carry no footage; replay them as cuts so recovered
        // projects match what a clean stop would have produced.
        let pauses = j.pauseIntervals.compactMap { p -> CutRange? in
            let a = max(p.start - origin, 0), b = min(p.end - origin, duration)
            return b > a ? CutRange(start: a, end: b, origin: .manual) : nil
        }
        tl.timeMap.cuts = (tl.timeMap.cuts + pauses).sorted { $0.start < $1.start }
        if meta.webcam != nil { tl.webcam = WebcamLayout() }
        guard meta.source.duration > 0, tl.timeMap.trimEnd > tl.timeMap.trimStart else { return nil }
        // F1: a crash can leave a partial viewport record; keep whole records only.
        ViewportLog.truncateToWholeRecords(at: url.appendingPathComponent("viewport.bin"))
        let file = ProjectFile(meta: meta, timeline: tl)
        try save(file)
        try clearJournal().get()
        return file
    }
}

public enum RecoveryScanner {
    /// All bundles in `library` that still have an unfinished journal.
    public static func scan(library: URL) -> [ProjectBundle] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: library, includingPropertiesForKeys: nil)) ?? []
        return urls.filter { $0.pathExtension == "lumen" }.map(ProjectBundle.init(url:)).filter(\.isUnfinished)
    }
}

public extension ProjectBundle {
    /// Writes a self-contained `.lumenshare` package. Caches, analysis, and
    /// journals are left out; imported clips are copied inside and their paths
    /// become bundle-relative so the package works on another Mac.
    @discardableResult
    func exportSharePackage(to destination: URL) throws -> URL {
        let fm = FileManager.default
        let staging = fm.temporaryDirectory.appendingPathComponent("lumen-share-\(UUID().uuidString).lumen")
        defer { try? fm.removeItem(at: staging) }
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        var file = try load()
        let fixed = ["screen.mov", "mic.caf", "system.caf", "webcam.mov",
                     "cursors.json", "events.bin", "ax.json", "frames.meta",
                     "viewport.bin", "transcript.json", "markers.json", "app-usage.json"]
        let extra = file.meta.additionalMicrophones.map { $0.track.file }
        guard extra.allSatisfy({ !$0.isEmpty && !$0.contains("/") && $0 != "." && $0 != ".." }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let required = ["screen.mov"] + (file.meta.mic == nil ? [] : ["mic.caf"])
            + (file.meta.system == nil ? [] : ["system.caf"])
            + (file.meta.webcam == nil ? [] : ["webcam.mov"]) + extra
        for name in required where !fm.fileExists(atPath: url.appendingPathComponent(name).path) {
            throw CocoaError(.fileReadNoSuchFile)
        }
        for name in Set(fixed + extra) {
            let source = url.appendingPathComponent(name)
            guard fm.fileExists(atPath: source.path) else { continue }
            try fm.copyItem(at: source, to: staging.appendingPathComponent(name))
        }
        var copied: [URL: String] = [:]
        func stageMedia(_ path: String) throws -> String {
            let source = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL
            if let existing = copied[source] { return existing }
            let attributes = try source.resourceValues(forKeys: [.isRegularFileKey])
            guard attributes.isRegularFile == true else { throw CocoaError(.fileReadCorruptFile) }
            let relative = "media/" + UUID().uuidString + (source.pathExtension.isEmpty ? "" : "." + source.pathExtension)
            let target = staging.appendingPathComponent(relative)
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: source, to: target)
            copied[source] = relative
            return relative
        }
        for i in file.timeline.clips.indices {
            file.timeline.clips[i].path = try stageMedia(file.timeline.clips[i].path)
        }
        for i in file.timeline.audio.lanes.indices {
            if let path = file.timeline.audio.lanes[i].path {
                file.timeline.audio.lanes[i].path = try stageMedia(path)
            }
        }
        if let path = file.timeline.audio.musicPath { file.timeline.audio.musicPath = try stageMedia(path) }
        // Bundled wallpapers remain symbolic names, user-selected files travel
        // with the project.
        if let path = file.timeline.style.backgroundImagePath, path.hasPrefix("/") {
            file.timeline.style.backgroundImagePath = try stageMedia(path)
        }
        if let path = file.timeline.webcam?.backdropImagePath, path.hasPrefix("/") {
            file.timeline.webcam?.backdropImagePath = try stageMedia(path)
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(file).write(to: staging.appendingPathComponent("project.json"), options: .atomic)

        let zip = destination.deletingLastPathComponent().appendingPathComponent(".lumen-share-\(UUID().uuidString).zip")
        defer { try? fm.removeItem(at: zip) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", "--sequesterRsrc", "--keepParent", staging.path, zip.path]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
        if fm.fileExists(atPath: destination.path) {
            _ = try fm.replaceItemAt(destination, withItemAt: zip)
        } else { try fm.moveItem(at: zip, to: destination) }
        return destination
    }

    /// Expands a `.lumenshare` package into the library and returns the local
    /// bundle. Names are uniqued so importing twice never overwrites work.
    static func installSharePackage(_ package: URL, into library: URL) throws -> ProjectBundle {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent("lumen-unpack-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: temp) }
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", package.path, temp.path]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw CocoaError(.fileReadCorruptFile) }
        let unpacked = (try fm.contentsOfDirectory(at: temp, includingPropertiesForKeys: nil))
            .first { $0.pathExtension == "lumen" }
            ?? temp.appendingPathComponent(package.deletingPathExtension().lastPathComponent)
        var name = unpacked.deletingPathExtension().lastPathComponent
        var destination = library.appendingPathComponent(name).appendingPathExtension("lumen")
        var n = 2
        while fm.fileExists(atPath: destination.path) {
            destination = library.appendingPathComponent("\(name) \(n)").appendingPathExtension("lumen")
            n += 1
        }
        try fm.copyItem(at: unpacked, to: destination)
        return ProjectBundle(url: destination)
    }

    /// A link other Lumen installs on this Mac can open directly.
    var shareLink: String {
        var components = URLComponents()
        components.scheme = "lumen"; components.host = "open"
        components.queryItems = [URLQueryItem(name: "path", value: url.path)]
        return components.string ?? url.absoluteString
    }
}
