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
    private var latest: [String: WaveformSourceVersion] = [:]

    public init(byteBudget: Int = 24 * 1024 * 1024) { budget = max(0, byteBudget) }

    public func waveform(for version: WaveformSourceVersion) async throws -> MusicWaveform {
        guard try WaveformSourceVersion.inspect(URL(fileURLWithPath: version.path)) == version else {
            throw CocoaError(.fileReadCorruptFile)
        }
        if let previous = latest[version.path], previous != version {
            jobs[previous]?.cancel()
            remove(previous)
        }
        latest[version.path] = version
        if let existing = values[version] { touch(version); return existing }
        if let job = jobs[version] {
            let result = try await job.value
            guard latest[version.path] == version else { throw CancellationError() }
            return result
        }
        let job = Task.detached(priority: .utility) {
            let url = URL(fileURLWithPath: version.path)
            guard try WaveformSourceVersion.inspect(url) == version else { throw CocoaError(.fileReadCorruptFile) }
            let waveform = try MusicWaveform.read(url)
            guard try WaveformSourceVersion.inspect(url) == version else { throw CocoaError(.fileReadCorruptFile) }
            return waveform
        }
        jobs[version] = job
        defer {
            jobs[version] = nil
            if latest[version.path] == version, values[version] == nil { latest[version.path] = nil }
        }
        let result = try await job.value
        guard latest[version.path] == version,
              try WaveformSourceVersion.inspect(URL(fileURLWithPath: version.path)) == version else {
            throw CancellationError()
        }
        // A path retains only its latest admitted decoded version.
        if result.storageBytes <= budget {
            values[version] = result
            bytes += result.storageBytes
            touch(version)
            while bytes > budget, let oldest = order.first {
                remove(oldest)
                if jobs[oldest] == nil, latest[oldest.path] == oldest { latest[oldest.path] = nil }
            }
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
