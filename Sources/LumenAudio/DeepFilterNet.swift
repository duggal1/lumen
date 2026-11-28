import Foundation
import Darwin
import os
import Synchronization

public enum DeepFilterNetError: Error {
    case unavailable, timedOut, failed(Int32), invalidOutput
}

public enum DeepFilterNet {
    public static var isAvailable: Bool {
        #if arch(arm64)
        return executable != nil
        #else
        return false
        #endif
    }

    /// env override → app bundle → SwiftPM resource → source checkout.
    static var executable: URL? {
        let fm = FileManager.default
        var candidates: [URL] = []
        if let path = ProcessInfo.processInfo.environment["LUMEN_DEEPFILTER"] {
            candidates.append(URL(fileURLWithPath: path))
        }
        if let resources = Bundle.main.resourceURL {
            candidates.append(resources.appendingPathComponent("DeepFilterNet/deep-filter"))
            candidates.append(resources.appendingPathComponent("deep-filter"))
        }
        if let module = Bundle.module.url(forResource: "deep-filter", withExtension: nil, subdirectory: "DeepFilterNet") {
            candidates.append(module)
        }
        let checkout = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        candidates.append(checkout.appendingPathComponent("Vendor/deepfilternet/deep-filter"))
        return candidates.first { fm.isExecutableFile(atPath: $0.path) }
    }

    /// Distinguish binary replacements and unavailable engines in both voice
    /// and full mix caches without hashing the executable on the hot path.
    static var cacheIdentity: String {
        guard isAvailable, let executable else { return "spectral" }
        let values = try? executable.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        return "df3|\(executable.path)|\(values?.fileSize ?? 0)|\(values?.contentModificationDate?.timeIntervalSince1970 ?? 0)"
    }

    public static func process(_ samples: [Float]) throws -> [Float] {
        try process(samples, strength: 1)
    }

    /// `strength` 0…1 maps to an attenuation limit of 12…32 dB. Deep enough to
    /// bury fan and room tone, shallow enough that the voice keeps its natural
    /// texture instead of sounding gated or underwater.
    public static func process(_ samples: [Float], strength: Double) throws -> [Float] {
        guard !samples.isEmpty else { return [] }
        guard isAvailable, let executable else { throw DeepFilterNetError.unavailable }
        let s = min(max(strength.isFinite ? strength : 1, 0), 1)
        let atten = 12 + 20 * s

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("lumen-voice-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let input = directory.appendingPathComponent("voice.wav")
        let output = directory.appendingPathComponent("output")
        // Pinned DF3: 480-sample STFT delay + two 480-sample lookahead frames.
        // Its CLI trims the delay but does not flush or process partial frames.
        let padding = 1440 + (480 - samples.count % 480) % 480
        // The CLI only reads 16-bit integer PCM. Float32 made it panic
        // ("TooWide") and silently downgrade the whole voice path.
        try AudioIO.writeMonoPCM16WAV(samples, paddingSamples: padding, to: input)

        let tuned = ["--compensate-delay", "--atten-lim-db", String(Int(atten.rounded())),
                     "--output-dir", output.path, input.path]
        let compatible = ["--compensate-delay", "--output-dir", output.path, input.path]

        let timeout = max(10, min(600, Double(samples.count) / AudioIO.fs * 0.75 + 5))
        var status = try run(executable, tuned, timeout: timeout)
        if status != 0 {
            try? FileManager.default.removeItem(at: output)
            status = try run(executable, compatible, timeout: timeout)
        }
        guard status == 0 else { throw DeepFilterNetError.failed(status) }

        let (channels, rate) = try AudioIO.decode(output.appendingPathComponent("voice.wav"))
        guard rate == AudioIO.fs, channels.count == 1, let voice = channels.first,
              voice.count >= samples.count, voice.count - samples.count < 480,
              voice.allSatisfy(\.isFinite) else { throw DeepFilterNetError.invalidOutput }
        return Array(voice.prefix(samples.count))
    }

    private static func run(_ executable: URL, _ arguments: [String], timeout: Double) throws -> Int32 {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        try process.run()
        guard finished.wait(timeout: .now() + timeout) == .success else {
            process.terminate()
            if finished.wait(timeout: .now() + 2) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
                _ = finished.wait(timeout: .now() + 2)
            }
            throw DeepFilterNetError.timedOut
        }
        return process.terminationStatus
    }
}

/// Which engine actually cleaned the last buffer. Observable so the default
/// voice path can be verified to use the model instead of quietly degrading.
public enum VoiceDenoiseEngine: String, Sendable {
    case deepFilterNet
    case spectralGate
    case off
}

/// Process-wide evidence of which engine actually cleaned voice. `lastEngine`
/// lives on one denoiser instance that production never reads, so without this
/// a silent degradation to the spectral gate left no signal outside a log line.
public enum VoiceProcessingDiagnostics {
    private struct Counters { var model = 0, fallback = 0 }
    private static let state = OSAllocatedUnfairLock(initialState: Counters())
    public static var modelRuns: Int { state.withLock { $0.model } }
    public static var fallbackCount: Int { state.withLock { $0.fallback } }
    public static func reset() { state.withLock { $0 = Counters() } }
    static func recordModel() { state.withLock { $0.model += 1 } }
    static func recordFallback() { state.withLock { $0.fallback += 1 } }
}

/// One DeepFilterNet3 pass. Spectral suppression is a last-resort fallback only
/// when the model binary is genuinely missing or fails — never the default.
public final class TrainedVoiceDenoiser: Denoiser, @unchecked Sendable {
    public let strength: Double
    private let lock = NSLock()
    private var currentEngine: VoiceDenoiseEngine = .off

    public init(strength: Double) { self.strength = strength }

    public var lastEngine: VoiceDenoiseEngine {
        lock.lock(); defer { lock.unlock() }
        return currentEngine
    }

    private func record(_ engine: VoiceDenoiseEngine) {
        lock.lock(); currentEngine = engine; lock.unlock()
    }

    public func process(_ x: [Float]) -> [Float] {
        guard DeepFilterNet.isAvailable else {
            record(.spectralGate)
            VoiceProcessingDiagnostics.recordFallback()
            Logger(subsystem: "com.lumen.studio", category: "audio")
                .error("DeepFilterNet unavailable; using spectral noise reduction")
            return SpectralGate(strength: strength).process(x)
        }
        do {
            let cleaned = try DeepFilterNet.process(x, strength: strength)
            record(.deepFilterNet)
            VoiceProcessingDiagnostics.recordModel()
            return cleaned
        } catch {
            record(.spectralGate)
            VoiceProcessingDiagnostics.recordFallback()
            Logger(subsystem: "com.lumen.studio", category: "audio")
                .error("DeepFilterNet failed; using spectral noise reduction: \(String(describing: error), privacy: .public)")
            return SpectralGate(strength: strength).process(x)
        }
    }
}

public let defaultDenoiser: any Denoiser = TrainedVoiceDenoiser(strength: 1)
