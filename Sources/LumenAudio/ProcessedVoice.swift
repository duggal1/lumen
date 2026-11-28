import Foundation
import AVFoundation
import CryptoKit
import LumenCore
import LumenProject

public enum CleanVoiceError: Error { case missingMicrophone }

struct ProcessedVoiceCache {
    /// Bump whenever the processing semantics change: every persisted voice
    /// and mix cache below is keyed by it, so an algorithm change can never
    /// be served a result produced by the old one.
    static let revision = "voice-v21-model-provenance"
    /// Full-program mix cache. Keyed by revision + exact settings + time map.
    /// Bumped when key samples were trimmed to their acoustic attack: an older
    /// cached mix still carries the pre-strike silence and must not be reused.
    static let mixRevision = "mix-v12-model-provenance"

    private struct Settings: Encodable {
        let noiseStrength: Double
        let engine: String
        let declickDepth: Double
        let dereverb: Double
        let clarity: Bool
        let studio: Double
        let studioMode: StudioMode
        let voiceBoost: Double

        init(_ plan: AudioPlan, hasKeys: Bool) {
            noiseStrength = plan.micClean ? (plan.noiseReductionStrength.isFinite ? clamp(plan.noiseReductionStrength, 0, 1) : 1) : 0
            engine = noiseStrength > 0 ? DeepFilterNet.cacheIdentity : "off"
            declickDepth = plan.declick && hasKeys ? plan.declickDepthDb : 0
            dereverb = plan.dereverb.isFinite ? clamp(plan.dereverb, 0, 1) : 0
            clarity = plan.voiceClarity
            studio = plan.studio.isFinite ? clamp(plan.studio, 0, 1) : 0
            studioMode = plan.studioMode
            voiceBoost = plan.voiceBoostDb.isFinite ? clamp(plan.voiceBoostDb, 0, 6) : 2.5
        }
    }

    /// The sample count is part of the identity: a 3 s read-ahead render and a
    /// full-program render of the same file must never share a cache slot.
    static func key(samples: [Float], plan: AudioPlan, keyTimes: [Double]) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var hash = SHA256()
        hash.update(data: Data(revision.utf8))
        withUnsafeBytes(of: samples.count) { hash.update(bufferPointer: $0) }
        samples.withUnsafeBytes { hash.update(bufferPointer: $0) }
        keyTimes.withUnsafeBytes { hash.update(bufferPointer: $0) }
        hash.update(data: try encoder.encode(Settings(plan, hasKeys: !keyTimes.isEmpty)))
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func read(_ url: URL, count: Int, rate: Double) -> [Float]? {
        guard let file = try? AVAudioFile(forReading: url),
              file.processingFormat.channelCount == 1, file.processingFormat.sampleRate == rate,
              file.length == count,
              let decoded = try? AudioIO.decode(url), let samples = decoded.channels.first,
              samples.count == count, samples.allSatisfy(\.isFinite) else { return nil }
        return samples
    }

    static func write(_ samples: [Float], rate: Double, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let temporary = url.deletingLastPathComponent().appendingPathComponent("\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: temporary) }
        try AudioIO.writeMonoWAV(samples, sampleRate: rate, to: temporary)
        // Same-directory atomic replacement avoids loading the entire WAV
        // into a second in-memory Data buffer just to publish the cache.
        if FileManager.default.fileExists(atPath: url.path) {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: temporary)
        } else {
            do { try FileManager.default.moveItem(at: temporary, to: url) }
            catch {
                guard FileManager.default.fileExists(atPath: url.path) else { throw error }
                _ = try FileManager.default.replaceItemAt(url, withItemAt: temporary)
            }
        }
    }

    /// Shared microphone chain for preview, stems, export and transcription caches.
    static func process(_ samples: [Float], plan: AudioPlan, keyTimes: [Double],
                        denoiser: (any Denoiser)? = nil,
                        cancelled: (@Sendable () -> Bool)? = nil) -> [Float] {
        guard cancelled?() != true else { return [] }
        let finite = samples.map { $0.isFinite ? $0 : 0 }
        let filtered = Cascade.apply(finite, [.highpass(70, fs: AudioIO.fs)])
        let clean = render(filtered, plan: plan, keyTimes: keyTimes,
                           denoiser: denoiser, cancelled: cancelled)
        guard cancelled?() != true else { return [] }
        let finished = VoiceStudio.finish(clean, vad: VAD.regions(clean), plan: plan)
        guard cancelled?() != true else { return [] }
        return finished
    }

    /// Apply noise reduction, then the separately configured keyboard declick.
    /// `cancelled` is polled between DSP chunks so an obsolete job (a seek, a
    /// newer edit, a closed editor) stops consuming CPU instead of running to
    /// the end of a 30-minute file. A cancelled render returns empty: the
    /// caller must treat that as "no result", never as silence.
    @discardableResult
    static func render(_ samples: [Float], plan: AudioPlan, keyTimes: [Double],
                       denoiser: (any Denoiser)? = nil,
                       cancelled: (@Sendable () -> Bool)? = nil) -> [Float] {
        let stopped: () -> Bool = { cancelled?() == true }
        let strength = plan.noiseReductionStrength.isFinite ? clamp(plan.noiseReductionStrength, 0, 1) : 1
        var voice = samples.map { $0.isFinite ? $0 : 0 }
        guard !stopped() else { return [] }

        if plan.micClean, strength > 0 {
            let engine = denoiser ?? TrainedVoiceDenoiser(strength: strength)
            let processed = engine.process(voice)
            // The neural engine is one subprocess call and cannot be interrupted
            // mid-run; the cancellation check keeps a cancelled job from paying
            // for any further stage (declick, dereverb) on top of it.
            if stopped() { return [] }
            // Third-party and injected denoisers must preserve sample count
            // and finite output. An invalid result must never shift the voice
            // relative to video or poison the persisted cache.
            if processed.count == voice.count, processed.allSatisfy(\.isFinite) {
                voice = processed
            }
        }

        let echo = plan.dereverb.isFinite ? clamp(plan.dereverb, 0, 1) : 0
        if echo > 0 {
            var predictor = WPE()
            predictor.taps = 12
            predictor.iterations = 1
            predictor.maxHz = 4_000
            let reduced = predictor.process(voice)
            if stopped() { return [] }
            if reduced.count == voice.count {
                let hop = 960, frames = (voice.count + 959) / 960
                var levels = [Double](repeating: -120, count: frames)
                for frame in 0..<frames {
                    let start = frame * hop, end = min(start + hop, voice.count)
                    var energy = 0.0
                    for i in start..<end { energy += Double(voice[i]) * Double(voice[i]) }
                    levels[frame] = 10 * log10(energy / Double(end - start) + 1e-12)
                }
                let body = levels.filter { $0 > -60 }.sorted()
                let reference = body.isEmpty ? -60 : body[body.count * 7 / 10]
                let coefficient = 1 - exp(-1 / (0.030 * AudioIO.fs))
                var wet = 0.20 * echo
                for i in voice.indices {
                    let tail = clamp((reference - levels[i / hop] - 6) / 12, 0, 1)
                    let target = echo * (0.20 + 0.45 * tail)
                    wet += (target - wet) * coefficient
                    if reduced[i].isFinite { voice[i] += (reduced[i] - voice[i]) * Float(wet) }
                }
            }
        }
        if plan.declick, !keyTimes.isEmpty {
            voice = Declick.process(voice, keyTimes: keyTimes, vad: VAD.regions(voice), depthDb: plan.declickDepthDb)
            if stopped() { return [] }
        }
        return stopped() ? [] : voice
    }
}

/// Source-file time, mono 16 kHz Float32 WAV. Add the recorded mic offset to word timestamps.
/// Passing the current audio settings includes unsaved editor changes in the cache key.
public func cleanVoiceURL(for project: ProjectBundle, settings: AudioPlan? = nil) async throws -> URL {
    let job = Task.detached(priority: .userInitiated) {
        try Task.checkCancellation()
        let file = try project.load()
        guard file.meta.mic != nil else { throw CleanVoiceError.missingMicrophone }
        let samples = try AudioIO.readMono(project.micURL)
        guard !samples.isEmpty else { throw CleanVoiceError.missingMicrophone }
        var plan = (settings ?? file.timeline.audio).studioPolicy()
        // Muting playback does not remove the voice source used for transcription.
        if plan.micMode == .off { plan.micMode = .standard }
        plan.micClean = true
        if plan.noiseReductionStrength <= 0 { plan.noiseReductionStrength = 1 }
        let origin = file.meta.clock.originHostSeconds
        let offset = (file.meta.mic?.startHostSeconds ?? origin) - origin
        let keyTimes = plan.declick ? ((try? project.events(origin: origin)) ?? [])
            .filter { $0.kind == .keyDown }.map { $0.t - offset }.filter { $0 >= 0 } : []
        let key = try ProcessedVoiceCache.key(samples: samples, plan: plan, keyTimes: keyTimes)
        let voiceURL = project.cacheURL.appendingPathComponent("voice-\(key)-48000.wav")
        let captionURL = project.cacheURL.appendingPathComponent("voice-\(key)-16000.wav")
        let count = Int((Double(samples.count) / 3).rounded())
        if ProcessedVoiceCache.read(captionURL, count: count, rate: 16_000) != nil { return captionURL }
        try Task.checkCancellation()
        let voice: [Float]
        if let cached = ProcessedVoiceCache.read(voiceURL, count: samples.count, rate: AudioIO.fs) {
            voice = cached
        } else {
            let engine = TrainedVoiceDenoiser(strength: plan.noiseReductionStrength)
            let rendered = ProcessedVoiceCache.process(samples, plan: plan, keyTimes: keyTimes, denoiser: engine)
            try Task.checkCancellation()
            guard !rendered.isEmpty else { throw CancellationError() }
            guard engine.lastEngine == .deepFilterNet || !DeepFilterNet.isAvailable else {
                // A degraded transcription may still be useful, but never
                // publish it under the model's cache key.
                let temporary = project.cacheURL.appendingPathComponent("caption-fallback-\(UUID().uuidString).wav")
                let fallback = try AudioIO.resampleMono(rendered, from: AudioIO.fs, to: 16_000)
                try ProcessedVoiceCache.write(fallback, rate: 16_000, to: temporary)
                return temporary
            }
            try ProcessedVoiceCache.write(rendered, rate: AudioIO.fs, to: voiceURL)
            voice = rendered
        }
        let transcription = try AudioIO.resampleMono(voice, from: AudioIO.fs, to: 16_000)
        try Task.checkCancellation()
        try ProcessedVoiceCache.write(transcription, rate: 16_000, to: captionURL)
        return captionURL
    }
    return try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
}