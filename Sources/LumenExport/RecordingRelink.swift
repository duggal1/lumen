import Foundation
@preconcurrency import AVFoundation
import LumenProject

/// Restore missing primary footage without changing edits or rewriting a
/// present master. The original source coordinate and time spaces must match.
public enum RecordingRelink {
    public static func restoreScreen(in bundle: ProjectBundle, from candidate: URL) async throws {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: bundle.screenURL.path) else {
            throw CocoaError(.fileWriteFileExists)
        }
        let source = try bundle.load().meta.source
        let asset = AVURLAsset(url: candidate)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw ExportError.writer("The replacement has no video track.")
        }
        let size = try await track.load(.naturalSize)
        let transform = try await track.load(.preferredTransform)
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration + 1 / max(source.fps, 1) >= source.duration,
              abs(size.width - Double(source.width)) < 1, abs(size.height - Double(source.height)) < 1,
              transform.isIdentity else {
            throw ExportError.writer("The replacement must match the original recording’s dimensions, orientation and duration.")
        }
        let staged = bundle.url.appendingPathComponent(".relink-\(UUID().uuidString).mov")
        defer { try? fm.removeItem(at: staged) }
        try await Task.detached(priority: .utility) { @Sendable in
            try FileManager.default.copyItem(at: candidate, to: staged)
        }.value
        try Task.checkCancellation()
        // moveItem refuses an existing destination, including a concurrent
        // successful relink. Keep the candidate's bytes intact.
        try fm.moveItem(at: staged, to: bundle.screenURL)
    }
}
