import Foundation

/// A replaced file is not the same audio resource, even at the same path.
public struct WaveformSourceVersion: Hashable, Sendable {
    public let path: String
    public let size: UInt64
    public let modified: Date
    public let device: UInt64
    public let inode: UInt64

    public static func inspect(_ url: URL) throws -> Self {
        let canonical = url.resolvingSymlinksInPath().standardizedFileURL
        let attributes = try FileManager.default.attributesOfItem(atPath: canonical.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? NSNumber,
              let modified = attributes[.modificationDate] as? Date,
              let device = attributes[.systemNumber] as? NSNumber,
              let inode = attributes[.systemFileNumber] as? NSNumber else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return Self(path: canonical.path, size: size.uint64Value, modified: modified,
                    device: device.uint64Value, inode: inode.uint64Value)
    }
}

/// Only one worker per source version; a bounded cache of immutable peaks.
/// A file modified during decoding is not published under its old version.
public actor MusicWaveformCache {
    public static let shared = MusicWaveformCache()
    private let budget: Int
    private var values: [WaveformSourceVersion: MusicWaveform] = [:]
    private var order: [WaveformSourceVersion] = []
    private var jobs: [WaveformSourceVersion: Task<MusicWaveform, Error>] = [:]
    private var bytes = 0

    public init(byteBudget: Int = 24 * 1024 * 1024) { budget = max(0, byteBudget) }

    public func waveform(for version: WaveformSourceVersion) async throws -> MusicWaveform {
        if let existing = values[version] { touch(version); return existing }
        if let job = jobs[version] { return try await job.value }
        let job = Task.detached(priority: .utility) {
            let url = URL(fileURLWithPath: version.path)
            guard try WaveformSourceVersion.inspect(url) == version else { throw CocoaError(.fileReadCorruptFile) }
            let waveform = try MusicWaveform.read(url)
            guard try WaveformSourceVersion.inspect(url) == version else { throw CocoaError(.fileReadCorruptFile) }
            return waveform
        }
        jobs[version] = job
        defer { jobs[version] = nil }
        let result = try await job.value
        // A path retains only its latest decoded version.
        for old in order.filter({ $0.path == version.path && $0 != version }) { remove(old) }
        if result.storageBytes <= budget {
            values[version] = result
            bytes += result.storageBytes
            touch(version)
            while bytes > budget, let oldest = order.first { remove(oldest) }
        }
        return result
    }

    private func touch(_ version: WaveformSourceVersion) {
        order.removeAll { $0 == version }
        order.append(version)
    }

    private func remove(_ version: WaveformSourceVersion) {
        if let old = values.removeValue(forKey: version) { bytes -= old.storageBytes }
        order.removeAll { $0 == version }
    }
}
