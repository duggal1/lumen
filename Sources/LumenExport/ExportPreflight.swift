import Foundation

/// Where free-space answers come from. Injectable so disk-full handling can
/// be tested without filling a real volume; production uses the filesystem
/// answer for the destination directory.
public protocol ExportDiskSpaceProvider: Sendable {
    /// Free bytes on the volume holding `directory`, or `nil` when the
    /// volume cannot be queried (callers must fail loudly, not guess).
    func freeBytes(at directory: URL) -> Int64?
}

public struct SystemExportDiskSpaceProvider: ExportDiskSpaceProvider {
    public init() {}
    public func freeBytes(at directory: URL) -> Int64? {
        let path = directory.path.isEmpty ? "." : directory.path
        if let attrs = try? FileManager.default.attributesOfFileSystem(forPath: path),
           let free = (attrs[.systemFreeSize] as? NSNumber)?.int64Value {
            return free
        }
        if let values = try? URL(fileURLWithPath: path, isDirectory: true)
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let free = values.volumeAvailableCapacityForImportantUsage {
            return free
        }
        return nil
    }
}

/// Preflight honesty for every video/GIF delivery: capability probe results
/// surfaced as typed errors, and a disk-space estimate checked BEFORE any
/// frame is rendered. A failed preflight writes nothing and leaves any
/// previous export at the destination untouched.
public enum ExportPreflight {
    /// Estimated encoded size in bytes. H.264/HEVC use the preset's planned
    /// bits-per-pixel (the same value the encoder bitrate is derived from).
    /// ProRes presets carry `bpp == 0` (lossy bitrate does not apply), so
    /// planning rates are used instead: ~3.5 bits/pixel for 422 HQ-class
    /// streams and ~5.5 bits/pixel for 4444 — deliberately mid-range Apple
    /// planning figures, not a promise; `validateDiskSpace` adds a margin.
    /// Invalid inputs saturate to `Int64.max` so they can never pass a
    /// free-space check by accident.
    public static func estimatedBytes(preset: ExportPreset, aspect: Double,
                                      durationSeconds: Double,
                                      includeAudio: Bool = true,
                                      audioBitrate: Int = 320_000) -> Int64 {
        let w = preset.width(aspect: aspect), h = preset.height
        guard w > 0, h > 0, preset.fps > 0, durationSeconds.isFinite, durationSeconds > 0 else {
            return Int64.max
        }
        let bitsPerPixel: Double
        switch preset.codec {
        case .prores: bitsPerPixel = 3.5
        case .prores4444: bitsPerPixel = 5.5
        case .h264, .hevc, .hevc10: bitsPerPixel = preset.bpp > 0 ? preset.bpp : 0.06
        }
        var bits = Double(w) * Double(h) * Double(preset.fps) * bitsPerPixel * durationSeconds
        if includeAudio { bits += Double(max(audioBitrate, 0)) * durationSeconds }
        let bytes = bits / 8
        guard bytes.isFinite, bytes >= 0 else { return Int64.max }
        return bytes >= Double(Int64.max) ? Int64.max : Int64(bytes.rounded(.up))
    }

    /// Throws `.invalidExportRequest` when `directory` is not an existing
    /// folder — exporting into a missing folder must be a named refusal,
    /// not a downstream writer error with no context.
    public static func validateDestinationDirectory(_ directory: URL) throws {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw ExportStageFailure(stage: .preflight, reason: .invalidExportRequest,
                                     detail: "Choose an existing output folder ('\(directory.path)' does not exist).")
        }
    }

    /// Requires `free >= estimatedBytes * margin` on the destination volume.
    /// Unknown free space (provider returned `nil`) fails loudly as
    /// `.invalidExportRequest` rather than silently assuming room.
    public static func validateDiskSpace(directory: URL, estimatedBytes: Int64,
                                         provider: ExportDiskSpaceProvider,
                                         margin: Double = 1.25) throws {
        guard estimatedBytes >= 0 else {
            throw ExportStageFailure(stage: .preflight, reason: .invalidExportRequest,
                                     detail: "Could not estimate the export size for this preset.")
        }
        guard let free = provider.freeBytes(at: directory) else {
            throw ExportStageFailure(stage: .preflight, reason: .invalidExportRequest,
                                     detail: "Could not determine the free space on the destination volume. Choose a folder on a local drive and try again.")
        }
        let requiredDouble = Double(estimatedBytes) * max(margin, 1)
        let required = requiredDouble >= Double(Int64.max) ? Int64.max : Int64(requiredDouble.rounded(.up))
        guard free >= required else {
            throw ExportStageFailure(stage: .preflight, reason: .insufficientDiskSpace,
                                     detail: "Not enough free space for this export: it needs about \(megabytes(required)) MB (including safety margin) but only \(megabytes(max(free, 0))) MB is free. Free up space or choose another folder.")
        }
    }

    /// GIF sizes are data-dependent (palette/LZW compression), so no
    /// byte estimate can honestly refuse a compressible GIF. Preflight only
    /// proves the volume is queryable and non-full; a disk that fills
    /// mid-GIF surfaces loudly at finalize/proof time, with the previous
    /// GIF preserved (see `Exporter.gif`).
    public static func validateGIFVolume(directory: URL, provider: ExportDiskSpaceProvider) throws {
        guard let free = provider.freeBytes(at: directory) else {
            throw ExportStageFailure(stage: .preflight, reason: .invalidExportRequest,
                                     detail: "Could not determine the free space on the destination volume. Choose a folder on a local drive and try again.")
        }
        guard free > 0 else {
            throw ExportStageFailure(stage: .preflight, reason: .insufficientDiskSpace,
                                     detail: "The destination volume is full. Free up space or choose another folder.")
        }
    }

    /// Full video preflight in fail-fast order: destination folder exists,
    /// combination is encodable on this Mac (static limits, then hardware
    /// probe), then the estimated size fits the destination volume. The
    /// capability probe is the only expensive step and it is cached by
    /// `ExportCapabilityMatrix`.
    public static func validateVideo(preset: ExportPreset, aspect: Double,
                                     durationSeconds: Double,
                                     destinationDirectory: URL,
                                     includeAudio: Bool = true,
                                     audioBitrate: Int = 320_000,
                                     diskSpace: ExportDiskSpaceProvider) throws {
        guard durationSeconds.isFinite, durationSeconds > 0 else {
            throw ExportStageFailure(stage: .preflight, reason: .invalidExportRequest,
                                     detail: "The timeline has no positive duration to export.")
        }
        try validateDestinationDirectory(destinationDirectory)
        try ExportCapabilityMatrix.shared.validate(preset, aspect: aspect)
        let estimate = estimatedBytes(preset: preset, aspect: aspect, durationSeconds: durationSeconds,
                                      includeAudio: includeAudio, audioBitrate: audioBitrate)
        try validateDiskSpace(directory: destinationDirectory, estimatedBytes: estimate, provider: diskSpace)
    }

    private static func megabytes(_ bytes: Int64) -> String {
        String(format: "%.0f", Double(bytes) / 1_048_576)
    }
}
