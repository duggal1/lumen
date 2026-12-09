import Foundation
import Accelerate
import AVFoundation
import CryptoKit
import os
import LumenCore
import LumenProject
import LumenDirector

public struct MixedAudio: Sendable {
    public var l: [Float], r: [Float]
    public var lufs: Double, truePeakDb: Double
    public init(l: [Float], r: [Float], lufs: Double, truePeakDb: Double) {
        self.l = l; self.r = r; self.lufs = lufs; self.truePeakDb = truePeakDb
    }
}

/// A bounded provisional PCM interval with an exact output-clock origin.
public struct PreviewAudioWindow: Sendable {
    public let startFrame: Int64
    public let audio: MixedAudio
    public var endFrame: Int64 { startFrame + Int64(audio.l.count) }
    public var start: Double { Double(startFrame) / AudioIO.fs }
    public var end: Double { Double(endFrame) / AudioIO.fs }
    public init(startFrame: Int64, audio: MixedAudio) {
        self.startFrame = startFrame; self.audio = audio
    }
}

/// An isolated, unmastered 32-bit float audio stem for professional editors.
/// Stems preserve the voice/system gain but do not duplicate effects or the
/// combined master limiter. Recombining stems needs mastering in the NLE.
public struct AudioStem: Sendable {
    public let name: String
    public let left: [Float]
    public let right: [Float]
    public init(name: String, left: [Float], right: [Float]) {
        self.name = name; self.left = left; self.right = right
    }
}

/// Extra recorded audio devices are separate immutable source files, on the
/// same host clock as the original screen and microphone.
public struct RecordedMicrophone: Sendable {
    public let deviceName: String, samples: [Float]
    public let offset: Double
    public init(deviceName: String, samples: [Float], offset: Double) {
        self.deviceName = deviceName; self.samples = samples; self.offset = offset
    }
}

/// A recorded track that is still on disk. Studio opens without decoding any
/// audio: the mixer resolves each source through a single-flight slot the first
/// time a sample is actually needed.
public struct RecordedMicrophoneSource: Sendable {
    public let deviceName: String
    public let url: URL
    public let offset: Double
    public init(deviceName: String, url: URL, offset: Double) {
        self.deviceName = deviceName; self.url = url; self.offset = offset
    }
}

/// Which part of the program a render covers. Both the preview prefix and the
/// exported program go through the same DSP and the same time map; only the
/// number of output samples differs.
public enum AudioRange: Sendable, Equatable {
    case whole
    case prefix(Double)

    public var seconds: Double? {
        if case .prefix(let s) = self { return s }
        return nil
    }
}

/// Mouse-button sound themes (plan §9.3, Track 8). Three user-selectable
/// themes rendered from real Sound-Library CC0 files. Every mapped file is a
/// Kenney CC0 1.0 recording per the Sound-Library collection manifest
/// (`mouse-down` ← mouseclick1, `mouse-up` ← mouserelease1, `click-soft-contact`
/// ← click1, `click-light` ← click4, `drop-snap` ← drop_003, `drop-soft` ←
/// drop_001); the preview-only Mechvibes mouse packs in Sound-Library are NOT
/// used. Bundled copies land under `Resources/Sounds/clicks/` with manifest
/// rows via Track 7 — this lane resolves exactly those paths and never
/// substitutes another recording for a missing one (plan §10).
///
/// Deterministic timeline-render semantics: mouse sounds exist only inside
/// the offline mix (`AudioMixer.mix` / `previewWindow` renders of the derived
/// cue list). Scrubbing, seeking, or moving the playhead never triggers a
/// sound; the only live playback is the settings panel's explicit audition
/// button, which does not touch the transport. Preview and export share this
/// lane, so what is heard in preview is bit-identical to what exports.
public enum MouseSoundTheme: String, Codable, CaseIterable, Sendable {
    case recorded, soft, off

    public var title: String {
        switch self {
        case .recorded: return "Recorded"
        case .soft: return "Soft"
        case .off: return "Off"
        }
    }

    /// Bundled path (relative to the Sounds root) for one event kind, or nil
    /// when the theme has no recording for it. `.off` never maps to a file.
    public func fileName(for kind: MouseSoundEventKind) -> String? {
        switch (self, kind) {
        case (.recorded, .click): return "clicks/mouse-down.wav"
        case (.recorded, .release): return "clicks/mouse-up.wav"
        case (.recorded, .dragRelease): return "clicks/drop-snap.wav"
        case (.soft, .click): return "clicks/click-soft-contact.wav"
        case (.soft, .release): return "clicks/click-light.wav"
        case (.soft, .dragRelease): return "clicks/drop-soft.wav"
        case (.off, _): return nil
        }
    }
}

/// Distinct mouse events with distinct real recordings. The derived cue list
/// emits only `.click` today (Director `CursorPipeline` records button-down);
/// `.release` / `.dragRelease` are rendered when a cue exists and are never
/// fabricated by pairing clicks. Wheel is deliberately absent: the only CC0
/// wheel takes are ~0.97 s multi-detent sequences (measured by
/// Tools/mouse-sound-harness), not single-detent ticks.
public enum MouseSoundEventKind: String, Sendable, CaseIterable {
    case click, release, dragRelease
}

public struct MouseSoundCue: Sendable, Equatable {
    /// Output-timeline seconds, placed sample-accurately like key cues.
    public var t: Double
    public var kind: MouseSoundEventKind
    /// Per-cue gain from derivation (historically `AudioPlan.clickGainDb`).
    public var gainDb: Double
    public init(t: Double, kind: MouseSoundEventKind, gainDb: Double) {
        self.t = t; self.kind = kind; self.gainDb = gainDb
    }
}

/// Per-theme mouse settings. Gains are stored per theme so switching themes
/// never loses the other theme's level. Bounds match the existing click
/// volume slider (-36...+6 dB). Non-finite stored values resolve to the
/// documented domain default for that theme — an explicit, tested default
/// (plan §10.3), never a silent substitution of another file.
public struct MouseSoundSettings: Codable, Sendable, Equatable {
    public var theme: MouseSoundTheme = .recorded
    public var recordedGainDb: Double = MouseSoundSettings.defaultRecordedGainDb
    public var softGainDb: Double = MouseSoundSettings.defaultSoftGainDb

    public static let defaultRecordedGainDb = -12.0
    public static let defaultSoftGainDb = -16.0
    public static let gainRangeDb: ClosedRange<Double> = -36...6

    public init(theme: MouseSoundTheme = .recorded,
                recordedGainDb: Double = MouseSoundSettings.defaultRecordedGainDb,
                softGainDb: Double = MouseSoundSettings.defaultSoftGainDb) {
        self.theme = theme; self.recordedGainDb = recordedGainDb; self.softGainDb = softGainDb
    }

    private enum CodingKeys: String, CodingKey { case theme, recordedGainDb, softGainDb }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        theme = try c.decodeIfPresent(MouseSoundTheme.self, forKey: .theme) ?? .recorded
        recordedGainDb = try c.decodeIfPresent(Double.self, forKey: .recordedGainDb) ?? Self.defaultRecordedGainDb
        softGainDb = try c.decodeIfPresent(Double.self, forKey: .softGainDb) ?? Self.defaultSoftGainDb
    }

    public var isEnabled: Bool { theme != .off }

    /// Effective clamped gain for a theme, or nil for `.off`.
    public func gainDb(for theme: MouseSoundTheme) -> Double? {
        switch theme {
        case .off: return nil
        case .recorded: return Self.clamped(recordedGainDb, fallback: Self.defaultRecordedGainDb)
        case .soft: return Self.clamped(softGainDb, fallback: Self.defaultSoftGainDb)
        }
    }

    public mutating func setGainDb(_ db: Double, for theme: MouseSoundTheme) {
        guard db.isFinite else { return }
        let value = min(max(db, Self.gainRangeDb.lowerBound), Self.gainRangeDb.upperBound)
        switch theme {
        case .recorded: recordedGainDb = value
        case .soft: softGainDb = value
        case .off: break // Off has no lane and therefore no gain to store.
        }
    }

    static func clamped(_ db: Double, fallback: Double) -> Double {
        db.isFinite ? min(max(db, gainRangeDb.lowerBound), gainRangeDb.upperBound) : fallback
    }
}

/// One take per (theme, kind), loaded once and shared by mix and preview.
/// A missing bundled file leaves that slot empty and logs a fault: the lane
/// renders silence for the slot instead of substituting another recording.
public struct MouseSoundLibrary: Sendable {
    public var takes: [MouseSoundTheme: [MouseSoundEventKind: KeyTake]] = [:]
    public init() {}

    public func take(_ theme: MouseSoundTheme, _ kind: MouseSoundEventKind) -> KeyTake? {
        takes[theme]?[kind]
    }

    public var identity: String {
        var hash = SHA256()
        for theme in MouseSoundTheme.allCases {
            for kind in MouseSoundEventKind.allCases {
                guard let take = take(theme, kind) else { continue }
                hash.update(data: Data("\(theme.rawValue)|\(kind.rawValue)|\(take.id)|\(take.samples.count)".utf8))
                take.samples.withUnsafeBytes { hash.update(bufferPointer: $0) }
            }
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    public static func load(root: URL? = nil) -> MouseSoundLibrary {
        var library = MouseSoundLibrary()
        let logger = Logger(subsystem: "com.lumen.studio", category: "audio")
        for theme in MouseSoundTheme.allCases where theme != .off {
            for kind in MouseSoundEventKind.allCases {
                guard let name = theme.fileName(for: kind) else { continue }
                let url = root.map { $0.appendingPathComponent(name) } ?? BundledAudioAssets.sound(named: name)
                guard let url, let pcm = try? AudioIO.readMono(url), !pcm.isEmpty,
                      pcm.allSatisfy(\.isFinite) else {
                    logger.fault("Mouse sound theme file missing or unreadable: \(name, privacy: .public)")
                    continue
                }
                library.takes[theme, default: [:]][kind] = KeyTake(id: name, samples: pcm)
            }
        }
        return library
    }
}

public enum MouseSoundLibraryCache {
    public static let shared = MouseSoundLibrary.load()
    public static let identity = shared.identity
}

/// Offline mouse-lane renderer. Sample-accurate placement, no variation
/// jitter (one take per slot, so repeats are bit-identical), cues sorted by
/// (time, kind) so input order never changes the result, and the shared
/// lookahead bus limiter so dense click bursts cannot clip. Ducking law
/// (plan §9.4): the lane sums under voice/system/music and passes through
/// the same master stage (-1 dBTP) as every other lane — no sidechain.
public enum MouseSoundEngine {
    public static func render(cues: [MouseSoundCue], library: MouseSoundLibrary,
                              settings: MouseSoundSettings, frames: Int, startFrame: Int64 = 0,
                              limiterCeiling: Float = 0.89) -> StereoBuffer {
        guard frames > 0 else { return StereoBuffer(l: [], r: []) }
        let zeros = StereoBuffer(l: [Float](repeating: 0, count: frames),
                                 r: [Float](repeating: 0, count: frames))
        guard settings.isEnabled, let themeGain = settings.gainDb(for: settings.theme) else { return zeros }
        // Mirror KeySoundEngine: a preview window gets a small limiter
        // warm-up so seek-window renders match the full mix at the boundary.
        let prefix = Int(min(max(startFrame, 0), 48_000))
        let suffix = prefix > 0 ? 144 : 0
        let renderStart = startFrame - Int64(prefix)
        guard frames <= Int.max - prefix - suffix else { return zeros }
        let total = frames + prefix + suffix
        var left = [Float](repeating: 0, count: total)
        var right = [Float](repeating: 0, count: total)
        func gain(_ db: Double) -> Float {
            guard db.isFinite else { return 0 }
            return Float(pow(10, min(max(db, -96), 24) / 20))
        }
        let logger = Logger(subsystem: "com.lumen.studio", category: "audio")
        var missingKinds = Set<MouseSoundEventKind>()
        let ordered = cues.sorted { ($0.t, $0.kind.rawValue) < ($1.t, $1.kind.rawValue) }
        for cue in ordered {
            guard cue.t.isFinite, cue.gainDb.isFinite else { continue }
            guard let take = library.take(settings.theme, cue.kind) else {
                missingKinds.insert(cue.kind); continue
            }
            let relative = cue.t * AudioIO.fs - Double(renderStart)
            guard relative.isFinite, relative >= -Double(take.samples.count), relative < Double(total) else { continue }
            let start = Int(relative.rounded())
            let first = max(0, -start), end = min(take.samples.count, total - start)
            guard first < end else { continue }
            let amplitude = gain(cue.gainDb + themeGain)
            for k in first..<end where take.samples[k].isFinite {
                let v = take.samples[k] * amplitude
                left[start + k] += v
                right[start + k] += v
            }
        }
        for kind in missingKinds.sorted(by: { $0.rawValue < $1.rawValue }) {
            logger.fault("Mouse sound slot silent, no bundled take: theme=\(settings.theme.rawValue, privacy: .public) kind=\(kind.rawValue, privacy: .public)")
        }
        BusLimiter(ceiling: limiterCeiling).process(left: &left, right: &right)
        if prefix > 0 {
            return StereoBuffer(l: Array(left[prefix..<(prefix + frames)]),
                                r: Array(right[prefix..<(prefix + frames)]))
        }
        return StereoBuffer(l: left, r: right)
    }
}

/// Single-flight, thread-safe cache of decoded source samples. The load runs
/// outside the lock, so a long decode never serialises other work; a second
/// caller for the same key waits for the first instead of decoding again.
private final class SampleCache: @unchecked Sendable {
    private let lock = NSCondition()
    private var values: [String: [Float]] = [:]
    private var loading: Set<String> = []

    func value(_ key: String, _ load: () -> [Float]?) -> [Float]? {
        lock.lock()
        if let v = values[key] { lock.unlock(); return v }
        if loading.contains(key) {
            while loading.contains(key) { lock.wait() }
            let v = values[key]
            lock.unlock()
            return v
        }
        loading.insert(key)
        lock.unlock()
        let produced = load()
        lock.lock()
        loading.remove(key)
        if let produced { values[key] = produced }
        lock.broadcast()
        lock.unlock()
        return produced
    }

    func install(_ key: String, _ value: [Float]) {
        lock.lock(); values[key] = value; loading.remove(key); lock.broadcast(); lock.unlock()
    }

    func has(_ key: String) -> Bool { lock.lock(); defer { lock.unlock() }; return values[key] != nil }

    /// Drops the whole-program copy once a bounded render has published its own
    /// prefix, so a long take does not hold two full decodes in memory.
    func remove(_ key: String) { lock.lock(); values[key] = nil; lock.unlock() }
}

/// The same single-flight shape for the one genuinely stereo source (the system
/// audio track), decoded once for both channels.
private final class StereoSampleCache: @unchecked Sendable {
    private let lock = NSCondition()
    private var values: [String: ([Float], [Float])] = [:]
    private var loading: Set<String> = []

    func value(_ key: String, _ load: () -> ([Float], [Float])?) -> ([Float], [Float])? {
        lock.lock()
        if let v = values[key] { lock.unlock(); return v }
        if loading.contains(key) {
            while loading.contains(key) { lock.wait() }
            let v = values[key]
            lock.unlock()
            return v
        }
        loading.insert(key)
        lock.unlock()
        let produced = load()
        lock.lock()
        loading.remove(key)
        if let produced { values[key] = produced }
        lock.broadcast()
        lock.unlock()
        return produced
    }

    func install(_ key: String, _ value: ([Float], [Float])) {
        lock.lock(); values[key] = value; loading.remove(key); lock.broadcast(); lock.unlock()
    }
}

/// One in-flight voice render. Waiters block on the job condition, never on a
/// lock that the DSP holds, and a cancelled waiter stops waiting immediately.
private final class VoiceJob: @unchecked Sendable {
    let key: String
    let lock = NSCondition()
    var result: [Float]?
    var finished = false
    var waiters = 0
    init(key: String) { self.key = key }
}

/// Offline mix of the whole timeline. Preview plays this buffer; export encodes it. One code path = they always match.
/// Processed microphone Float32 WAVs are cached by source content and exact settings.
public final class AudioMixer: @unchecked Sendable {
    private struct MusicCache { var identity: String; var track: MusicTrack?; var lufs: Double }
    private struct VoiceKey: Hashable { var mic: Int; var settings: String }

    /// Voice sits at -16 LUFS before the master stage. Music reference is 6 dB hotter so the default
    /// `musicGainDb` (-18) lands the bed ~12 dB under the voice at rest (plan 10.3).
    static let voiceRefLUFS = -16.0, musicRefLUFS = -10.0

    /// The first audible window. Long enough to cover a click cue, the typing
    /// cues that follow it and the first phrase of speech; short enough that
    /// the neural denoiser renders it in a fraction of a second.
    public static let firstWindowSeconds = 4.0

    private let mic: [Float]?, micOffset: Double, sys: [Float]?, sysRight: [Float]?, sysOffset: Double
    private let extraMicrophones: [RecordedMicrophone]
    private let cacheDir: URL?
    /// Key-down times in MIC-FILE time (events rebased by micOffset by the caller).
    /// Empty disables declick (tests call this directly).
    private let keyTimes: [Double]
    private let bank = SFXBank()

    // MARK: Source resolution (lazy: opening a project reads no audio)

    private let samples = SampleCache()
    private let stereo = StereoSampleCache()
    private let micURL: URL?
    private let systemURL: URL?
    private var extraSources: [RecordedMicrophoneSource] = []
    private let prefixSeconds: Double

    // MARK: Voice work (single-flight, cancellable; one lock, held only for
    // cache lookup and publication)

    private let state = NSLock()
    private var voice: [VoiceKey: [Float]] = [:]
    private var jobs: [String: VoiceJob] = [:]
    private var music: MusicCache?
    private var imported: [String: MusicTrack] = [:]
    private var importOrder: [String] = []
    private var importBytes = 0
    private let importBudget = 48 * 1024 * 1024
    private let keyBankLock = NSLock()
    private var keyBank: [String: [Int: [Float]]] = [:]
    private var customDenoiser: (any Denoiser)?

    public var denoiser: any Denoiser {
        get { state.lock(); defer { state.unlock() }; return customDenoiser ?? defaultDenoiser }
        set {
            state.lock()
            customDenoiser = newValue
            voice.removeAll()
            state.unlock()
        }
    }

    // Mouse lane (plan §9.3): theme settings live on the mixer until the
    // AudioPlan persistence patch lands (orchestrator-owned Models.swift);
    // the library override mirrors `denoiser` as a rendering/test seam.
    private var customMouseSoundSettings: MouseSoundSettings?
    public var mouseSoundSettings: MouseSoundSettings {
        get { state.lock(); defer { state.unlock() }; return customMouseSoundSettings ?? MouseSoundSettings() }
        set { state.lock(); customMouseSoundSettings = newValue; state.unlock() }
    }

    private var customMouseSoundLibrary: MouseSoundLibrary?
    public var mouseSoundLibrary: MouseSoundLibrary? {
        get { state.lock(); defer { state.unlock() }; return customMouseSoundLibrary }
        set { state.lock(); customMouseSoundLibrary = newValue; state.unlock() }
    }

    func resolvedMouseLibrary() -> MouseSoundLibrary {
        mouseSoundLibrary ?? MouseSoundLibraryCache.shared
    }

    private var defaultDenoiser: any Denoiser { TrainedVoiceDenoiser(strength: 1) }

    public init(mic: [Float]?, micOffset: Double, system: [Float]?, systemOffset: Double,
                systemRight: [Float]? = nil,
                additionalMicrophones: [RecordedMicrophone] = [], cacheDir: URL? = nil,
                keyTimes: [Double] = []) {
        self.mic = mic; self.micOffset = micOffset; sys = system
        sysRight = systemRight; sysOffset = systemOffset
        extraMicrophones = additionalMicrophones; self.cacheDir = cacheDir
        self.keyTimes = keyTimes
        micURL = nil; systemURL = nil; prefixSeconds = Self.firstWindowSeconds
        if let mic { samples.install("mic:whole", mic) }
        if let system { stereo.install("system:whole", (system, systemRight ?? system)) }
        for (i, extra) in additionalMicrophones.enumerated() { samples.install("extra:\(i)", extra.samples) }
        if let cacheDir { try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true) }
    }

    /// Studio's opening path: the tracks stay on disk until a render needs
    /// them. Nothing here touches the file system.
    public init(micURL: URL?, micOffset: Double, systemURL: URL?, systemOffset: Double,
                additionalMicrophones: [RecordedMicrophoneSource] = [], cacheDir: URL? = nil,
                keyTimes: [Double] = [], prefixSeconds: Double = AudioMixer.firstWindowSeconds) {
        self.mic = nil; self.micOffset = micOffset; self.sys = nil; sysRight = nil; sysOffset = systemOffset
        self.micURL = micURL; self.systemURL = systemURL
        extraMicrophones = []; extraSources = additionalMicrophones
        self.cacheDir = cacheDir; self.keyTimes = keyTimes
        self.prefixSeconds = max(0.25, prefixSeconds)
        if let cacheDir { try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true) }
    }

    /// Background preparation publishes decoded tracks here, so the first Play
    /// never pays for a decode it could have done while the window opened.
    public func installAudio(mic: [Float]? = nil, system: [Float]? = nil, systemRight: [Float]? = nil,
                             additionalMicrophones: [RecordedMicrophone] = []) {
        if let mic { samples.install("mic:whole", mic) }
        if let system { stereo.install("system:whole", (system, systemRight ?? system)) }
        for (i, extra) in additionalMicrophones.enumerated() { samples.install("extra:\(i)", extra.samples) }
    }

    private func micSamples(_ range: AudioRange) -> [Float]? {
        if let mic { return mic }
        guard let micURL else { return nil }
        switch range {
        case .whole: return samples.value("mic:whole") { try? AudioIO.readMono(micURL) }
        case .prefix(let s): return samples.value("mic:\(s)s") { try? AudioIO.readMonoPrefix(micURL, seconds: s) }
        }
    }

    private func systemSamples(_ range: AudioRange) -> ([Float], [Float])? {
        if let sys { return (sys, sysRight ?? sys) }
        guard let systemURL else { return nil }
        switch range {
        case .whole: return stereo.value("system:whole") { try? AudioIO.readStereo(systemURL) }
        case .prefix(let s): return stereo.value("system:\(s)s") { try? AudioIO.readStereoPrefix(systemURL, seconds: s) }
        }
    }

    private func extraCount() -> Int { extraMicrophones.count + extraSources.count }

    private func extraSource(_ index: Int) -> (name: String, offset: Double, url: URL?, samples: [Float]?) {
        if index < extraMicrophones.count {
            let m = extraMicrophones[index]
            return (m.deviceName, m.offset, nil, m.samples)
        }
        let s = extraSources[index - extraMicrophones.count]
        return (s.deviceName, s.offset, s.url, nil)
    }

    private func extraSamples(_ index: Int, _ range: AudioRange) -> [Float]? {
        let source = extraSource(index)
        if let provided = source.samples { return provided }
        guard let url = source.url else { return nil }
        let key = "extra:\(index)"
        switch range {
        case .whole: return samples.value(key) { try? AudioIO.readMono(url) }
        case .prefix(let s): return samples.value("\(key):\(s)s") { try? AudioIO.readMonoPrefix(url, seconds: s) }
        }
    }

    // MARK: Voice processing

    /// The processed microphone for one output range. Single-flight per
    /// (source, settings, sample count): a second caller for the same key waits
    /// on the job instead of re-running the denoiser, and no lock is held
    /// across the DSP, the disk cache read or the disk cache write.
    private func voiceChain(_ plan: AudioPlan, micIndex: Int, range: AudioRange,
                            cancelled: (@Sendable () -> Bool)? = nil) -> [Float]? {
        guard plan.micMode != .off else { return nil }
        guard let samples = extraOrMicSamples(micIndex, range), !samples.isEmpty else { return nil }
        let keys = micIndex == 0 && plan.declick ? keyTimes : []
        let signature: String
        do { signature = try ProcessedVoiceCache.key(samples: samples, plan: plan, keyTimes: keys) }
        catch { return nil }
        let key = VoiceKey(mic: micIndex, settings: signature)
        // Only the full-program render is worth persisting: a prefix is a
        // provisional window and must never occupy the full render's slot.
        let diskURL: URL? = {
            guard !hasCustomDenoiser, range.seconds == nil, let cacheDir else { return nil }
            return cacheDir.appendingPathComponent("voice-\(signature)-48000.wav")
        }()
        return voiceProcessed(key: key, signature: signature, samples: samples, plan: plan,
                              keyTimes: keys, diskURL: diskURL, cancelled: cancelled)
    }

    private var hasCustomDenoiser: Bool {
        state.lock(); defer { state.unlock() }
        return customDenoiser != nil
    }

    private func extraOrMicSamples(_ micIndex: Int, _ range: AudioRange) -> [Float]? {
        micIndex == 0 ? micSamples(range) : extraSamples(micIndex - 1, range)
    }

    private func voiceProcessed(key: VoiceKey, signature: String, samples: [Float], plan: AudioPlan,
                                keyTimes: [Double], diskURL: URL?,
                                cancelled: (@Sendable () -> Bool)?) -> [Float]? {
        state.lock()
        if let cached = voice[key] { state.unlock(); return cached }
        if let existing = jobs[signature] {
            existing.waiters += 1
            state.unlock()
            return waitFor(existing, cancelled: cancelled)
        }
        let job = VoiceJob(key: signature)
        jobs[signature] = job
        let denoiser = customDenoiser
        state.unlock()

        if let diskURL, let cached = ProcessedVoiceCache.read(diskURL, count: samples.count, rate: AudioIO.fs) {
            publish(job, key: key, value: cached)
            return cached
        }
        let trained = TrainedVoiceDenoiser(strength: plan.noiseReductionStrength)
        let processed = ProcessedVoiceCache.process(samples, plan: plan, keyTimes: keyTimes,
                                                   denoiser: denoiser ?? trained, cancelled: cancelled)
        // A cancelled render produces no result at all: silence would be a lie.
        guard !(processed.isEmpty && cancelled?() == true) else {
            finish(job, key: key, value: nil)
            return nil
        }
        let degraded = denoiser == nil && plan.micClean && plan.noiseReductionStrength > 0 &&
            DeepFilterNet.isAvailable && trained.lastEngine != .deepFilterNet
        if degraded {
            // Deliver the safe result to current waiters; the next request can
            // retry instead of reusing a failed neural invocation forever.
            finish(job, key: key, value: processed)
            return processed
        }
        if let diskURL, cancelled?() != true { try? ProcessedVoiceCache.write(processed, rate: AudioIO.fs, to: diskURL) }
        publish(job, key: key, value: processed)
        return processed
    }

    private func publish(_ job: VoiceJob, key: VoiceKey, value: [Float]?) {
        state.lock()
        if let value { voice[key] = value }
        if voice.count >= max(3, extraCount() + 1) { voice.removeAll() }
        jobs.removeValue(forKey: job.key)
        state.unlock()
        job.lock.lock()
        job.result = value
        job.finished = true
        job.lock.broadcast()
        job.lock.unlock()
    }

    /// Same as `publish`, but the job produced nothing: waiters still wake up
    /// instead of blocking behind work that no longer exists.
    private func finish(_ job: VoiceJob, key: VoiceKey, value: [Float]?) {
        state.lock(); jobs.removeValue(forKey: job.key); state.unlock()
        job.lock.lock(); job.result = value; job.finished = true; job.lock.broadcast(); job.lock.unlock()
    }

    private func waitFor(_ job: VoiceJob, cancelled: (@Sendable () -> Bool)?) -> [Float]? {
        job.lock.lock()
        while !job.finished {
            if cancelled?() == true {
                job.waiters -= 1
                job.lock.unlock()
                return nil
            }
            // Recompute the deadline every round. A fixed deadline that has
            // already passed makes `wait(until:)` return immediately forever:
            // the waiter then spins on the condition lock at 100 % CPU and can
            // starve the publisher, so a 400 ms render never lands. Polling in
            // 50 ms slices keeps cancellation responsive without the spin.
            job.lock.wait(until: Date().addingTimeInterval(0.05))
        }
        let result = job.result
        job.waiters -= 1
        job.lock.unlock()
        return result
    }

    /// Start the expensive neural pass while the editor prepares its first
    /// frame. Cancellable by default: a warm-up runs inside a task, and
    /// cancelling that task stops the DSP between chunks instead of leaving a
    /// subprocess and a render running for a closed editor.
    public func prepareVoice(_ plan: AudioPlan, cancelled: (@Sendable () -> Bool)? = { Task.isCancelled }) {
        for index in -1..<extraCount() where cancelled?() != true {
            _ = voiceChain(plan, micIndex: index + 1, range: .whole, cancelled: cancelled)
        }
    }

    /// Renders the first audible window now. Studio calls this before it lets
    /// the clock start, so the first played frames have their audio.
    public func prepareFirstWindow(_ plan: AudioPlan, cancelled: (@Sendable () -> Bool)? = nil) -> Bool {
        guard cancelled?() != true else { return false }
        for index in -1..<extraCount() where cancelled?() != true {
            _ = voiceChain(plan, micIndex: index + 1, range: .prefix(prefixSeconds), cancelled: cancelled)
        }
        return cancelled?() != true
    }

    private func loadMusic(_ path: String?) -> MusicCache? {
        guard let path else { return nil }
        let url = URL(fileURLWithPath: path), identity = fileIdentity(url)
        state.lock()
        if let m = music, m.identity == identity { state.unlock(); return m }
        state.unlock()
        let t = AudioIO.loadMusic(url)
        let c = MusicCache(identity: identity, track: t, lufs: t.map { Loudness.integrated([$0.l, $0.r]) } ?? -70)
        // Do not publish a failed decode or content that changed during read.
        if t != nil, fileIdentity(url) == identity {
            state.lock(); music = c; state.unlock()
        }
        return c
    }

    private func importTrack(_ path: String) -> MusicTrack? {
        let url = URL(fileURLWithPath: path), identity = fileIdentity(url)
        state.lock()
        let cached = imported[identity]
        if cached != nil { importOrder.removeAll { $0 == identity }; importOrder.append(identity) }
        state.unlock()
        if let cached { return cached }
        guard let (l, r) = try? AudioIO.readStereo(url),
              !l.isEmpty, l.count == r.count else { return nil }
        let result = MusicTrack(l: l, r: r)
        state.lock()
        let cost = (l.count + r.count) * MemoryLayout<Float>.stride
        if cost <= importBudget, fileIdentity(url) == identity {
            if let previous = imported.removeValue(forKey: identity) {
                importBytes -= (previous.l.count + previous.r.count) * MemoryLayout<Float>.stride
            }
            importOrder.removeAll { $0 == identity }
            while importBytes > importBudget - cost, !importOrder.isEmpty {
                let evicted = importOrder.removeFirst()
                if let track = imported.removeValue(forKey: evicted) {
                    importBytes -= (track.l.count + track.r.count) * MemoryLayout<Float>.stride
                }
            }
            imported[identity] = result
            importOrder.append(identity); importBytes += cost
        }
        state.unlock()
        return result
    }

    // MARK: Building blocks (mapped lives in AudioMapped.swift)

    /// Loop with 0.5 s crossfade to length n, 0.3 s fade-in, 1.5 s fade-out.
    /// A bounded render keeps the fade-in and drops the fade-out, so the prefix
    /// of the music bed is the same signal the full mix will have.
    static func fit(_ m: MusicTrack, n: Int, fadeOut: Bool = true) -> ([Float], [Float]) {
        let fs = AudioIO.fs, len = m.l.count
        let xf = min(Int(0.5 * fs), len / 2)
        guard len > 0, m.r.count == len else { return ([Float](repeating: 0, count: n), [Float](repeating: 0, count: n)) }
        var L = [Float](repeating: 0, count: n), R = L, i = 0
        while i < n {
            let c = min(len, n - i)
            for k in 0..<c {
                var a: Float = 1
                if i > 0 && k < xf { a = Float(k) / Float(xf) }                                   // crossfade in
                if c == len && k >= len - xf && i + len < n { a = Float(len - k) / Float(xf) }    // overlapped tail fades out
                L[i + k] += m.l[k] * a
                R[i + k] += m.r[k] * a
            }
            i += max(len - xf, 1)
        }
        for k in 0..<n {
            let fin = min(1, Float(k) / Float(0.3 * fs))
            let fout = fadeOut ? min(1, Float(n - k) / Float(1.5 * fs)) : 1
            let g = fin * fout
            L[k] *= g; R[k] *= g
        }
        return (L, R)
    }

    /// Resolve every unmuted music lane into a value-level bed and its decoded
    /// stereo track. A bed whose file cannot be decoded is skipped, never
    /// replaced by silence or a fabricated loop.
    private func musicBeds(_ tl: Timeline) -> ([MusicBed], [UUID: MusicBed.PCM]) {
        var beds: [MusicBed] = []
        var tracks: [UUID: MusicBed.PCM] = [:]
        for lane in tl.audio.lanes where lane.role == .music && !lane.mute {
            guard let path = lane.path, let track = importTrack(path) else { continue }
            let bed = MusicBed(lane: lane)
            beds.append(bed)
            tracks[bed.id] = MusicBed.PCM(left: track.l, right: track.r)
        }
        return (beds, tracks)
    }

    // MARK: Mix

    /// Separate WAV stems in the same OUTPUT timeline as the encoded movie.
    /// This is intentionally opt-in, since it requires extra offline processing.
    public func stems(_ tl: Timeline) -> [AudioStem] {
        guard tl.derived != nil else { return [] }
        let fs = AudioIO.fs, n = Int(tl.compositionDuration * fs) + 1
        guard n > 0 else { return [] }
        let a = tl.audio, tm = tl.timeMap
        var result: [AudioStem] = []

        if a.micMode != .off, let voice = voiceChain(a, micIndex: 0, range: .whole) {
            let mapped = Self.mapped(voice, offset: micOffset, tm: tm,
                                     n: n, muteRamps: a.muteMicInRamps)
            let gain = Float(pow(10, clamp(a.micGainDb, -60, 24) / 20))
            let channel = mapped.map { $0 * gain }
            result.append(AudioStem(name: "microphone", left: channel, right: channel))
        }
        if a.micMode != .off {
            for index in 0..<extraCount() {
                guard let processed = voiceChain(a, micIndex: index + 1, range: .whole) else { continue }
                let mapped = Self.mapped(processed, offset: extraSource(index).offset,
                                         tm: tm, n: n, muteRamps: a.muteMicInRamps)
                let gain = Float(pow(10, clamp(a.micGainDb, -60, 24) / 20))
                let channel = mapped.map { $0 * gain }
                result.append(AudioStem(name: "microphone-\(index + 2)", left: channel, right: channel))
            }
        }

        if let (left, right) = systemSamples(.whole) {
            let l = Self.mapped(left, offset: sysOffset, tm: tm, n: n, muteRamps: true)
            let r = Self.mapped(right, offset: sysOffset, tm: tm, n: n, muteRamps: true)
            let gain = Float(pow(10, clamp(a.systemGainDb, -60, 24) / 20))
            result.append(AudioStem(name: "system", left: l.map { $0 * gain }, right: r.map { $0 * gain }))
        }

        var voiceIndex = 0
        for lane in a.lanes where (lane.role == .voiceover || lane.role == .sfx) && !lane.mute {
            guard let path = lane.path, let track = importTrack(path) else { continue }
            voiceIndex += 1
            var left = [Float](repeating: 0, count: n), right = left
            guard lane.placement.isFinite, lane.placement >= 0, lane.placement < Double(n) / fs else { continue }
            let start = Int(lane.placement * fs)
            let available = min(track.l.count, track.r.count)
            let trim = lane.trimStart.flatMap { $0.isFinite ? max($0, 0) : nil } ?? 0
            let source = Int(min(trim * fs, Double(available)))
            let length = lane.trimDuration.flatMap { $0.isFinite ? max($0, 0) : nil }
            let count = min(n - start, length.map { Int(min($0 * fs, Double(available - source))) } ?? available - source)
            let gain = Float(pow(10, clamp(lane.gainDb, -60, 24) / 20))
            let fade = min(Int(fs * 0.01), count / 2)
            for i in 0..<count {
                let edge = fade > 0 ? min(1, Float(min(i, count - i - 1)) / Float(fade)) : 1
                left[start + i] = track.l[source + i] * gain * edge
                right[start + i] = track.r[source + i] * gain * edge
            }
            result.append(AudioStem(name: "\(lane.role.rawValue)-\(voiceIndex)", left: left, right: right))
        }
        let (beds, bedTracks) = musicBeds(tl)
        if !beds.isEmpty {
            for musicStem in MusicBed.stems(beds, tracks: bedTracks, duck: tl.derived?.duck,
                                             outputSamples: n, fs: fs) {
                result.append(AudioStem(name: musicStem.name, left: musicStem.left, right: musicStem.right))
            }
        }
        return result.map { stem in
            var left = stem.left, right = stem.right
            Self.silenceClips(tl, &left, &right, fs: fs)
            return AudioStem(name: stem.name, left: left, right: right)
        }
    }

    /// Imported clips have picture but no mixable audio yet. Zeroing their
    /// spans stops the recording's last sample from droning under them.
    static func silenceClips(_ tl: Timeline, _ L: inout [Float], _ R: inout [Float], fs: Double) {
        for clip in tl.clips {
            let a = max(Int(clip.start * fs), 0), b = min(Int(clip.end * fs) + 1, L.count)
            guard b > a else { continue }
            for i in a..<b { L[i] = 0; R[i] = 0 }
        }
    }

    /// Full-program mix, exactly what export encodes. An exact valid cache is
    /// reused: reopening a project must not re-run a multi-minute DSP pass to
    /// produce a buffer that is already on disk.
    public func mix(_ tl: Timeline, cancelled: (@Sendable () -> Bool)? = nil) -> MixedAudio? {
        guard let d = tl.derived, cancelled?() != true else { return nil }
        let duration = tl.compositionDuration
        guard duration.isFinite, duration >= 0, duration * AudioIO.fs < Double(Int.max / 2) else { return nil }
        let n = Int(duration * AudioIO.fs) + 1
        let signature = mixSignature(tl, n: n)
        if let cached = mixCacheRead(signature: signature, n: n), mixSignature(tl, n: n) == signature {
            return cancelled?() == true ? nil : cached
        }
        let fallbackBefore = VoiceProcessingDiagnostics.fallbackCount
        let out = render(tl, derived: d, n: n, range: .whole, cancelled: cancelled)
        // Never cache an old decode under a replacement file's identity.
        if let out, let signature, cancelled?() != true,
           mixSignature(tl, n: n) == signature,
           VoiceProcessingDiagnostics.fallbackCount == fallbackBefore {
            mixCacheWrite(signature: signature, mix: out)
        }
        return out
    }

    /// True when this project has anything to play. A silent project (no mic,
    /// no system track, no lanes, no music and no cues) must not be blocked on
    /// audio that does not exist.
    /// Studio microphone preview must play the canonical processed program.
    /// Neural work is prepared before transport starts, never on a refill deadline.
    public func requiresCanonicalPreview(_ tl: Timeline) -> Bool {
        let a = tl.audio
        return a.micMode != .off && a.micClean && a.noiseReductionStrength > 0 &&
            (micURL != nil || mic != nil || extraCount() > 0)
    }

    public func hasProgram(_ tl: Timeline) -> Bool {
        let a = tl.audio
        if a.micMode != .off, micURL != nil || mic != nil || extraCount() > 0 { return true }
        if sys != nil || systemURL != nil { return true }
        if a.musicPath != nil { return true }
        if a.lanes.contains(where: { !$0.mute && $0.path != nil && ($0.role == .voiceover || $0.role == .music || $0.role == .sfx) }) { return true }
        if a.soundEffectsEnabled, let cues = tl.derived?.cues, !cues.isEmpty { return true }
        return false
    }

    /// The bounded first audible window. Same DSP, same time map, same master
    /// formula; provisional only in the loudness reference, which the full mix
    /// replaces at a synchronized boundary.
    public func mixFirstWindow(_ tl: Timeline, cancelled: (@Sendable () -> Bool)? = nil) -> MixedAudio? {
        guard let d = tl.derived else { return nil }
        let full = Int(tl.compositionDuration * AudioIO.fs) + 1
        let n = min(full, max(Int(prefixSeconds * AudioIO.fs) + 1, 1))
        guard n > 0 else { return nil }
        return render(tl, derived: d, n: n, range: .prefix(prefixSeconds), cancelled: cancelled)
    }

    private func render(_ tl: Timeline, derived d: DerivedTracks, n: Int, range: AudioRange,
                        cancelled: (@Sendable () -> Bool)?) -> MixedAudio? {
        guard cancelled?() != true else { return nil }
        let fs = AudioIO.fs, a = tl.audio, tm = tl.timeMap
        var L = [Float](repeating: 0, count: n), R = L
        var hasProgram = false                                   // voice / system / music (not just SFX)

        if a.micMode != .off, let v = voiceChain(a, micIndex: 0, range: range, cancelled: cancelled) {
            let gain = Float(pow(10, clamp(a.micGainDb, -60, 24) / 20))
            guard Self.addMappedMono(v, offset: micOffset, tm: tm, muteRamps: a.muteMicInRamps,
                                     gain: gain, left: &L, right: &R, cancelled: cancelled) else { return nil }
            hasProgram = true
        }
        if a.micMode != .off {
            for index in 0..<extraCount() {
                guard let processed = voiceChain(a, micIndex: index + 1, range: range, cancelled: cancelled) else { continue }
                let gain = Float(pow(10, clamp(a.micGainDb, -60, 24) / 20))
                guard Self.addMappedMono(processed, offset: extraSource(index).offset, tm: tm,
                    muteRamps: a.muteMicInRamps, gain: gain, left: &L, right: &R, cancelled: cancelled) else { return nil }
                hasProgram = true
            }
        }
        if let (left, right) = systemSamples(range) {
            let gain = Float(pow(10, clamp(a.systemGainDb, -60, 24) / 20))
            guard Self.addMappedChannel(left, offset: sysOffset, tm: tm, muteRamps: true,
                gain: gain, output: &L, cancelled: cancelled),
                Self.addMappedChannel(right, offset: sysOffset, tm: tm, muteRamps: true,
                gain: gain, output: &R, cancelled: cancelled) else { return nil }
            hasProgram = true
        }
        for lane in a.lanes where !lane.mute && (lane.role == .voiceover || lane.role == .sfx) {
            guard let path = lane.path, let track = importTrack(path) else { continue }
            guard lane.placement.isFinite, lane.placement >= 0, lane.placement < Double(n) / fs else { continue }
            let offset = Int(lane.placement * fs)
            let sourceCount = min(track.l.count, track.r.count)
            let trimStart = lane.trimStart.flatMap { $0.isFinite ? max($0, 0) : nil } ?? 0
            let sourceOffset = Int(min(trimStart * fs, Double(sourceCount)))
            let available = sourceCount - sourceOffset
            let duration = lane.trimDuration.flatMap { $0.isFinite ? max($0, 0) : nil }
            let trimmedCount = duration.map { Int(min($0 * fs, Double(available))) } ?? available
            let count = min(n - offset, trimmedCount)
            guard count > 0 else { continue }
            let gain = Float(pow(10, clamp(lane.gainDb, -60, 24) / 20))
            let fadeLength = min(Int(0.01 * fs), count / 2)
            for i in 0..<count {
                let fadeIn = fadeLength > 0 ? min(1, Float(i) / Float(fadeLength)) : 1
                let fadeOut = fadeLength > 0 ? min(1, Float(count - i - 1) / Float(fadeLength)) : 1
                let g = gain * min(fadeIn, fadeOut)
                L[offset + i] += track.l[sourceOffset + i] * g
                R[offset + i] += track.r[sourceOffset + i] * g
            }
            hasProgram = true
        }
        let (beds, bedTracks) = musicBeds(tl)
        if !beds.isEmpty {
            let rendered = MusicBed.render(beds: beds, tracks: bedTracks, duck: d.duck,
                                            outputSamples: n, fs: fs)
            for i in 0..<n { L[i] += rendered.left[i]; R[i] += rendered.right[i] }
            hasProgram = true
        }
        if let mc = loadMusic(a.musicPath), let mt = mc.track {
            let (ml, mr) = Self.fit(mt, n: n, fadeOut: range.seconds == nil)
            let norm = mc.lufs > -60 ? clamp(Self.musicRefLUFS - mc.lufs, -24, 24) : 0
            let g = Float(pow(10, (norm + a.musicGainDb) / 20))
            for i in 0..<n {
                var dk: Float = 1
                if !d.duck.isEmpty {
                    let p = Double(i) / fs * 100
                    let i0 = min(Int(p), d.duck.count - 1), i1 = min(i0 + 1, d.duck.count - 1)
                    dk = d.duck[i0] + (d.duck[i1] - d.duck[i0]) * Float(p - Double(i0))
                }
                L[i] += ml[i] * g * dk; R[i] += mr[i] * g * dk
            }
            hasProgram = true
        }

        // Real recorded CC0 one-shots, routed with per-class round-robin and a
        // bus limiter. Replaces the old single-file-per-key Mechvibes path and
        // the old click mp3s; key releases carry their own recorded timestamps.
        // Mouse clicks render on their own theme lane below (plan §9.3):
        // the derived list emits button-down as `.click` only, so release and
        // drag-release slots stay silent until Director emits those cues.
        let mouse = mouseSoundSettings
        let activeCues = d.cues.filter { cue in
            switch cue.kind {
            case .key, .keyUp: return a.soundEffectsEnabled && a.keySounds
            case .click: return a.soundEffectsEnabled && a.clickSounds && mouse.isEnabled
            case .whooshIn, .whooshOut: return false
            }
        }
        let keyCues = activeCues.filter { $0.kind == .key || $0.kind == .keyUp }
        let clickCues = activeCues.filter { $0.kind == .click }
        // An offline mix must not emit real-time UI feedback for every cue.
        if !keyCues.isEmpty {
            var settings = KeyMixSettings()
            settings.keyLevelDb = a.typingLevelDb - 5   // one gain stage; preserve default headroom
            var router = KeyVariationRouter()
            let sfx = KeySoundEngine.render(cues: keyCues, library: KeySoundLibraryCache.shared,
                                            router: &router, settings: settings, frames: n)
            for i in 0..<n { L[i] += sfx.l[i]; R[i] += sfx.r[i] }
        }
        if !clickCues.isEmpty {
            let mapped = clickCues.map { MouseSoundCue(t: $0.t, kind: .click, gainDb: $0.gainDb) }
            let sfx = MouseSoundEngine.render(cues: mapped, library: resolvedMouseLibrary(),
                                              settings: mouse, frames: n)
            for i in 0..<n { L[i] += sfx.l[i]; R[i] += sfx.r[i] }
        }
        guard cancelled?() != true else { return nil }
        Self.silenceClips(tl, &L, &R, fs: fs)
        let result = AudioMaster.process([L, R], plan: a, hasProgram: hasProgram)
        return cancelled?() == true ? nil : result
    }

    private func renderCues(_ tl: Timeline, startFrame: Int64, left: inout [Float], right: inout [Float],
                            cancelled: (@Sendable () -> Bool)? = nil) {
        let a = tl.audio
        guard a.soundEffectsEnabled, cancelled?() != true, let cues = tl.derived?.cues else { return }
        let mouse = mouseSoundSettings
        let active = cues.filter { cue in
            guard cue.t.isFinite else { return false }
            switch cue.kind {
            case .key, .keyUp: return a.keySounds
            case .click: return a.clickSounds && mouse.isEnabled
            case .whooshIn, .whooshOut: return false
            }
        }
        let keyCues = active.filter { $0.kind == .key || $0.kind == .keyUp }
        let clickCues = active.filter { $0.kind == .click }
        if !keyCues.isEmpty {
            var settings = KeyMixSettings()
            settings.keyLevelDb = a.typingLevelDb - 5
            var router = KeyVariationRouter()
            let sfx = KeySoundEngine.render(cues: keyCues, library: KeySoundLibraryCache.shared,
                                            router: &router, settings: settings, frames: left.count, startFrame: startFrame)
            for i in left.indices { left[i] += sfx.l[i]; right[i] += sfx.r[i] }
        }
        // Same deterministic lane as the full mix: preview windows render the
        // mouse lane from cues, never from scrub/playhead events (plan §9.3).
        if !clickCues.isEmpty {
            let mapped = clickCues.map { MouseSoundCue(t: $0.t, kind: .click, gainDb: $0.gainDb) }
            let sfx = MouseSoundEngine.render(cues: mapped, library: resolvedMouseLibrary(),
                                              settings: mouse, frames: left.count, startFrame: startFrame)
            for i in left.indices { left[i] += sfx.l[i]; right[i] += sfx.r[i] }
        }
    }

    /// Bounded program for any seek position, while the canonical
    /// enhanced mix is produced independently. Every sample is evaluated on
    /// the same output clock; no decode from the beginning of a long file.
    public func previewWindow(_ tl: Timeline, at time: Double, seconds: Double = 4,
                              cancelled: (@Sendable () -> Bool)? = nil) -> PreviewAudioWindow? {
        let fs = AudioIO.fs
        guard time.isFinite, seconds.isFinite, seconds > 0, tl.compositionDuration.isFinite else { return nil }
        let startFrame = Int64((max(time, 0) * fs).rounded())
        let total = Int64((max(tl.compositionDuration, 0) * fs).rounded(.up)) + 1
        let count = Int(min(Int64(clamp(seconds, 0.25, 6) * fs), max(total - startFrame, 0)))
        guard count > 0 else { return nil }
        let start = Double(startFrame) / fs
        let tm = tl.timeMap, a = tl.audio
        var left = [Float](repeating: 0, count: count), right = left

        func sample(_ samples: [Float], at position: Double) -> Float {
            guard position.isFinite, position >= 0, position < Double(samples.count) else { return 0 }
            let i = Int(position), next = min(i + 1, samples.count - 1)
            return samples[i] + (samples[next] - samples[i]) * Float(position - Double(i))
        }

        // Cut seams split read ranges: a one-hour source cut never requires
        // loading the skipped hour to play a four-second output window.
        var boundaries = [0, count]
        for cut in tm.cuts {
            let position = Int((tm.output(atSource: cut.end) * fs).rounded()) - Int(startFrame)
            if position > 0, position < count { boundaries.append(position) }
        }
        let block = Int(fs * 0.5)
        if count > block { boundaries += Array(stride(from: block, to: count, by: block)) }
        boundaries = Array(Set(boundaries)).sorted()

        func mixRecorded(url: URL?, provided: [Float]?, providedRight: [Float]?, offset: Double,
                         gainDb: Double, mono: Bool, muteRamps: Bool) {
            guard url != nil || provided != nil else { return }
            let gain = Float(pow(10, clamp(gainDb.isFinite ? gainDb : 0, -60, 24) / 20))
            for segment in 0..<(boundaries.count - 1) {
                if cancelled?() == true { return }
                let lo = boundaries[segment], hi = boundaries[segment + 1]
                let t0 = start + Double(lo) / fs
                let t1 = start + Double(hi - 1) / fs
                if t0 >= tm.outputDuration { continue }
                let s0 = tm.source(atOutput: t0) - offset
                let s1 = tm.source(atOutput: min(t1, tm.outputDuration)) - offset
                let sourceLo = max(0, min(s0, s1) - 0.005), sourceHi = max(s0, s1) + 0.005
                guard sourceHi > sourceLo, sourceHi - sourceLo <= 32 else { continue }
                let decoded: (left: [Float], right: [Float], origin: Double)
                if let provided { decoded = (provided, providedRight ?? provided, 0) }
                else if let url, let data = try? AudioIO.readStereoWindow(url, from: sourceLo, to: sourceHi) { decoded = data }
                else { continue }
                let step = 48
                var i = lo
                while i < hi {
                    let j = min(i + step, hi)
                    let o0 = start + Double(i) / fs
                    let o1 = start + Double(max(j - 1, i)) / fs
                    if o0 >= tm.outputDuration { break }
                    let first = tm.source(atOutput: o0) - offset
                    let last = tm.source(atOutput: min(o1, tm.outputDuration)) - offset
                    let speed = j > i + 1 ? (last - first) * fs / Double(j - i - 1) : 1
                    if !(muteRamps && speed > 1.2) {
                        for k in i..<j {
                            let u = Double(k - i) / Double(max(j - i - 1, 1))
                            let source = (first + (last - first) * u - decoded.origin) * fs
                            let l = sample(decoded.left, at: source)
                            let r = sample(decoded.right, at: source)
                            if mono {
                                let value = (l + r) * 0.5 * gain
                                left[k] += value; right[k] += value
                            } else {
                                left[k] += l * gain; right[k] += r * gain
                            }
                        }
                    }
                    i = j
                }
            }
        }
        if a.micMode != .off {
            mixRecorded(url: micURL, provided: mic, providedRight: nil, offset: micOffset,
                        gainDb: a.micGainDb + a.voiceBoostDb, mono: true, muteRamps: a.muteMicInRamps)
            for index in 0..<extraCount() {
                let source = extraSource(index)
                mixRecorded(url: source.url, provided: source.samples, providedRight: nil, offset: source.offset,
                            gainDb: a.micGainDb + a.voiceBoostDb, mono: true, muteRamps: a.muteMicInRamps)
            }
        }
        // At this boundary the two channels contain only the mono microphone
        // bus. Clean it once per playback window, before adding stereo media.
        if a.micMode != .off, a.micClean, a.noiseReductionStrength > 0,
           left.contains(where: { $0 != 0 }) {
            guard cancelled?() != true else { return nil }
            let selected = hasCustomDenoiser ? denoiser : TrainedVoiceDenoiser(strength: a.noiseReductionStrength)
            let clean = selected.process(left)
            guard cancelled?() != true else { return nil }
            if clean.count == count, clean.allSatisfy(\.isFinite) {
                left = clean
                right = clean
            }
        }
        mixRecorded(url: systemURL, provided: sys, providedRight: sysRight, offset: sysOffset,
                    gainDb: a.systemGainDb, mono: false, muteRamps: true)

        // Imported voiceover is on the output clock. Read only its overlap.
        for lane in a.lanes where (lane.role == .voiceover || lane.role == .sfx) && !lane.mute {
            if cancelled?() == true { return nil }
            guard let path = lane.path else { continue }
            let trim = max(lane.trimStart ?? 0, 0)
            let lo = max(start, lane.placement)
            let hi = min(start + Double(count) / fs, lane.placement + (lane.trimDuration ?? tl.compositionDuration))
            guard hi > lo, let data = try? AudioIO.readStereoWindow(URL(fileURLWithPath: path),
                 from: lo - lane.placement + trim, to: hi - lane.placement + trim + 0.002) else { continue }
            let gain = Float(pow(10, clamp(lane.gainDb, -60, 24) / 20))
            for i in max(0, Int(((lo - start) * fs).rounded()))..<min(count, Int(((hi - start) * fs).rounded())) {
                let pos = (start + Double(i) / fs - lane.placement + trim - data.origin) * fs
                left[i] += sample(data.left, at: pos) * gain
                right[i] += sample(data.right, at: pos) * gain
            }
        }

        // The existing value-level music plan provides the same loop period,
        // trim, fade and duck semantics without allocating the entire output.
        let (beds, tracks) = musicBeds(tl)
        for bed in beds {
            guard let track = tracks[bed.id] else { continue }
            let plan = MusicBed.plan(bed, track: track, outputSamples: Int(total), fs: fs)
            guard plan.isRenderable else { continue }
            let lo = max(Int(startFrame), plan.start), hi = min(Int(startFrame) + count, plan.start + plan.count)
            guard hi > lo else { continue }
            for output in lo..<hi {
                let value = MusicBed.sample(plan, track: track, duck: tl.derived?.duck, at: output, fs: fs)
                let i = output - Int(startFrame)
                left[i] += value.left
                right[i] += value.right
            }
        }
        // Older projects store a single legacy music bed instead of lanes.
        // Render only the requested overlap using its loop and duck settings.
        if let mc = loadMusic(a.musicPath), let track = mc.track, !track.l.isEmpty, track.l.count == track.r.count {
            let length = track.l.count
            let xf = min(Int(0.5 * fs), length / 2)
            let period = max(length - xf, 1)
            let norm = mc.lufs > -60 ? clamp(Self.musicRefLUFS - mc.lufs, -24, 24) : 0
            let gain = Float(pow(10, (norm + a.musicGainDb) / 20))
            for k in 0..<count {
                let output = Int(startFrame) + k
                let cycle = output / period, phase = output % period
                let overlap = cycle > 0 && phase < xf
                let blend = overlap ? Float(phase) / Float(max(xf, 1)) : 1
                let previous = phase + period
                let fade = min(1, Float(output) / Float(0.3 * fs), Float(max(Int(total) - output, 0)) / Float(1.5 * fs))
                let g = gain * fade * MusicBed.duckGain(tl.derived?.duck, atSample: output, fs: fs)
                left[k] += (sample(track.l, at: Double(phase)) * blend + sample(track.l, at: Double(previous)) * (1 - blend)) * g
                right[k] += (sample(track.r, at: Double(phase)) * blend + sample(track.r, at: Double(previous)) * (1 - blend)) * g
            }
        }
        if cancelled?() == true { return nil }
        renderCues(tl, startFrame: startFrame, left: &left, right: &right, cancelled: cancelled)
        for clip in tl.clips {
            let lo = max(Int((clip.start * fs).rounded()) - Int(startFrame), 0)
            let hi = min(Int((clip.end * fs).rounded()) - Int(startFrame), count)
            if hi > lo { for i in lo..<hi { left[i] = 0; right[i] = 0 } }
        }
        // No independent loudness normalization per window: it would cause
        // obvious pumping at the rolling-window boundary. Only a safety limit.
        let ceiling = Float(pow(10, -1.0 / 20))
        let gain = Float(pow(10, clamp(a.outputGainDb, -60, 24) / 20))
        for i in 0..<count {
            let l = left[i] * gain, r = right[i] * gain
            let peak = max(abs(l), abs(r))
            let trim = peak > ceiling ? ceiling / peak : 1
            left[i] = l.isFinite ? l * trim : 0; right[i] = r.isFinite ? r * trim : 0
        }
        return PreviewAudioWindow(startFrame: startFrame,
                                  audio: MixedAudio(l: left, r: right, lufs: -120, truePeakDb: -1))
    }

    // MARK: Mix cache (exact, keyed by media identity + algorithm + settings + time map)

    private func mixSignature(_ tl: Timeline, n: Int) -> String? {
        guard cacheDir != nil else { return nil }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        var hash = SHA256()
        hash.update(data: Data((ProcessedVoiceCache.mixRevision + "|\(n)|\(customDenoiser == nil ? DeepFilterNet.cacheIdentity : "custom")").utf8))
        hash.update(data: Data(KeySoundLibraryCache.identity.utf8))
        hash.update(data: Data(resolvedMouseLibrary().identity.utf8))
        if let d = try? encoder.encode(mouseSoundSettings) { hash.update(data: d) }
        if let d = try? encoder.encode(tl.audio) { hash.update(data: d) }
        if let d = try? encoder.encode(tl.timeMap) { hash.update(data: d) }
        for clip in tl.clips {
            hash.update(data: Data("\(clip.path)|\(clip.start)|\(clip.end)".utf8))
        }
        if let derived = tl.derived {
            for cue in derived.cues {
                let isKey: Int
                switch cue.kind { case .key, .keyUp: isKey = 1; default: isKey = 0 }
                hash.update(data: Data("\(cue.t)|\(cue.gainDb)|\(cue.keyCode)|\(isKey)|\(cue.isKeyRelease)|\(cue.kind)".utf8))
            }
            // The duck envelope is derived audio: a different envelope means a
            // different music bed, so it belongs in the identity.
            derived.duck.withUnsafeBytes { hash.update(bufferPointer: $0) }
        }
        for file in [micURL, systemURL] {
            if let file { hash.update(data: Data(fileIdentity(file).utf8)) }
        }
        for source in extraSources { hash.update(data: Data(fileIdentity(source.url).utf8)) }
        for extra in extraMicrophones {
            hash.update(data: Data("\(extra.offset)".utf8))
            extra.samples.withUnsafeBytes { hash.update(bufferPointer: $0) }
        }
        // AudioPlan encodes paths, not their backing media revisions. Include
        // both imported lane sources and the legacy music bed in cache identity.
        if let path = tl.audio.musicPath {
            hash.update(data: Data(fileIdentity(URL(fileURLWithPath: path)).utf8))
        }
        for lane in tl.audio.lanes {
            if let path = lane.path {
                hash.update(data: Data(fileIdentity(URL(fileURLWithPath: path)).utf8))
            }
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Fast filesystem revision identity; ordinary edits/replacements
    /// invalidate the cache. This is not a cryptographic content digest.
    private func fileIdentity(_ url: URL) -> String {
        // Fresh URL avoids stale URL resource values after an external edit.
        let fresh = URL(fileURLWithPath: url.path)
        guard let s = try? fresh.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .fileResourceIdentifierKey]) else {
            return "\(url.path)|missing"
        }
        let identifier = s.fileResourceIdentifier.map { String(describing: $0) } ?? ""
        return "\(url.path)|\(s.fileSize ?? 0)|\(s.contentModificationDate?.timeIntervalSince1970 ?? 0)|\(identifier)"
    }

    private func mixCacheRead(signature: String?, n: Int) -> MixedAudio? {
        guard let signature, let cacheDir else { return nil }
        let url = cacheDir.appendingPathComponent("mix-\(signature).caf")
        guard let (l, r) = try? AudioIO.readStereo(url), l.count == n, r.count == n else { return nil }
        let ch = [l, r]
        return MixedAudio(l: l, r: r, lufs: Loudness.integrated(ch), truePeakDb: Loudness.truePeakDb(ch))
    }

    private func mixCacheWrite(signature: String, mix: MixedAudio) {
        guard let cacheDir else { return }
        let url = cacheDir.appendingPathComponent("mix-\(signature).caf")
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        let temporary = cacheDir.appendingPathComponent("mix-\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: temporary) }
        do {
            try AudioIO.writeCAF(mix.l, mix.r, to: temporary)
            try FileManager.default.moveItem(at: temporary, to: url)
        } catch {
            // A cache that cannot be written must never fail a mix.
        }
    }
}

/// Bounded audio scheduling on the output timeline. Source preparation and
/// playback are independent: a seek allocates at most four seconds of PCM,
/// regardless of recording length. Queued buffers are never interrupted just
/// because the processed mix became available.
public final class PreviewAudioPlayer: @unchecked Sendable {
    private let engine = AVAudioEngine(), node = AVAudioPlayerNode(), previewNode = AVAudioPlayerNode()
    private let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48000, channels: 2, interleaved: false)!
    private struct State: Sendable {
        var program: PreviewAudioWindow?
        var queuedEnd: Int64 = 0
        var queued = false
        var lastL: Float = 0
        var lastR: Float = 0
        var bridgeNext = false
    }
    private let state = OSAllocatedUnfairLock(initialState: State())
    private static let rate = 48000.0
    private static let chunkFrames = 192000

    public init() {
        engine.attach(node); engine.attach(previewNode)
        engine.connect(node, to: engine.mainMixerNode, format: fmt)
        engine.connect(previewNode, to: engine.mainMixerNode, format: fmt)
    }

    public var outputLatency: Double { engine.isRunning ? engine.outputNode.presentationLatency : 0 }
    public var isLoaded: Bool { state.withLock { !($0.program?.audio.l.isEmpty ?? true) } }
    public var duration: Double { state.withLock { $0.program?.end ?? 0 } }
    public var queuedThrough: Double { state.withLock { Double($0.queuedEnd) / Self.rate } }
    public var hasQueuedAudio: Bool { state.withLock { $0.queued } }

    public func contains(_ t: Double) -> Bool {
        guard t.isFinite else { return false }
        let f = Int64((max(t, 0) * Self.rate).rounded())
        return state.withLock { guard let p = $0.program else { return false }; return f >= p.startFrame && f < p.endFrame }
    }
    public func warm() { if !engine.isRunning { try? engine.start() } }

    /// Plays the selected click at the current click level without touching
    /// the timeline playback node, so the preview never desyncs transport.
    public func stopClickPreview() { previewNode.stop() }

    public func previewClick(_ plan: AudioPlan) {
        guard plan.soundEffectsEnabled, plan.clickSounds else { return }
        let library = KeySoundLibraryCache.shared
        guard let take = library.clickTake(plan.clickTone), !take.samples.isEmpty else { return }
        var settings = KeyMixSettings()
        settings.clickTone = plan.clickTone; settings.clickLevelDb = plan.sfxGainDb
        var router = KeyVariationRouter()
        let audition = KeySoundEngine.render(
            cues: [SFXCue(t: 0, kind: .click, gainDb: plan.clickGainDb)],
            library: library, router: &router, settings: settings, frames: take.samples.count)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: fmt,
                                            frameCapacity: AVAudioFrameCount(audition.l.count)) else { return }
        buffer.frameLength = AVAudioFrameCount(audition.l.count)
        for i in audition.l.indices {
            buffer.floatChannelData![0][i] = audition.l[i]
            buffer.floatChannelData![1][i] = audition.r[i]
        }
        if !engine.isRunning { try? engine.start() }
        previewNode.stop()
        previewNode.scheduleBuffer(buffer, at: nil, options: .interrupts)
        previewNode.play()
    }


    /// Installs an immutable final program without copying its entire PCM into
    /// an AVAudioPCMBuffer. Existing queued raw audio plays to its boundary.
    public func load(_ m: MixedAudio?) {
        state.withLock { s in
            if s.queued { s.bridgeNext = true }
            s.program = m.map { PreviewAudioWindow(startFrame: 0, audio: $0) }
        }
    }

    public func loadWindow(_ window: PreviewAudioWindow) {
        state.withLock { $0.program = window }
    }

    private func makeBuffer(_ p: PreviewAudioWindow, start: Int64, bridge: (Float, Float)?) -> AVAudioPCMBuffer? {
        let offset = Int(start - p.startFrame)
        guard offset >= 0, offset < p.audio.l.count, p.audio.r.count == p.audio.l.count else { return nil }
        let count = min(Self.chunkFrames, p.audio.l.count - offset)
        guard count > 0, let buffer = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(count)),
              let channels = buffer.floatChannelData else { return nil }
        buffer.frameLength = AVAudioFrameCount(count)
        p.audio.l.withUnsafeBufferPointer { channels[0].update(from: $0.baseAddress! + offset, count: count) }
        p.audio.r.withUnsafeBufferPointer { channels[1].update(from: $0.baseAddress! + offset, count: count) }
        if let bridge {
            // Smooth the raw-to-master boundary; this is a short de-click
            // bridge, not a time shift or overlapping duplicated content.
            let fade = min(480, count)
            for i in 0..<fade {
                let w = Float(i + 1) / Float(fade)
                channels[0][i] = bridge.0 * (1 - w) + channels[0][i] * w
                channels[1][i] = bridge.1 * (1 - w) + channels[1][i] * w
            }
        }
        return buffer
    }

    @discardableResult private func enqueue(start: Int64) -> Bool {
        let snap = state.withLock { $0 }
        guard let p = snap.program,
              let buffer = makeBuffer(p, start: start, bridge: snap.bridgeNext ? (snap.lastL, snap.lastR) : nil),
              let c = buffer.floatChannelData else { return false }
        node.scheduleBuffer(buffer, at: nil, options: [], completionHandler: nil)
        let count = Int(buffer.frameLength)
        let l = c[0][count - 1], r = c[1][count - 1]
        state.withLock {
            $0.queuedEnd = start + Int64(count); $0.queued = true
            $0.lastL = l; $0.lastR = r; $0.bridgeNext = false
        }
        return true
    }

    /// Appends exactly the next output interval. No duplicated/omitted samples
    /// at a seek-window boundary. A superseded request cannot append.
    @discardableResult public func appendWindow(_ window: PreviewAudioWindow) -> Bool {
        let accepted = state.withLock { s -> Bool in
            guard s.queued, s.queuedEnd == window.startFrame else { return false }
            s.program = window
            return true
        }
        return accepted && enqueue(start: window.startFrame)
    }

    @discardableResult public func refill() -> Bool {
        let s = state.withLock { $0 }
        guard s.queued else { return false }
        return enqueue(start: s.queuedEnd)
    }

    @discardableResult public func play(from t: Double, atHostSeconds h: Double) -> Double {
        stop()
        guard t.isFinite else { return h }
        let startFrame = Int64((max(t, 0) * Self.rate).rounded())
        if !engine.isRunning { do { try engine.start() } catch { return h } }
        guard enqueue(start: startFrame) else { return h }
        let latency = outputLatency
        let start = max(h - latency, HostClock.now() + 0.005)
        node.play(at: AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: start)))
        return max(h, start + latency)
    }

    /// Compatibility entry point: the new program takes over the next
    /// unscheduled sample, not the playhead from an earlier host instant.
    @discardableResult public func upgrade(to m: MixedAudio, atContent t: Double, crossfade: Double = 0.03) -> Bool {
        load(m)
        return refill()
    }

    public func stop() {
        node.stop()
        state.withLock { $0.queued = false; $0.queuedEnd = 0; $0.bridgeNext = false }
    }
}
