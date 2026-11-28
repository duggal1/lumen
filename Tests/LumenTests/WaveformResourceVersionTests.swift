import Foundation
import Testing
import LumenAudio

@Suite struct WaveformResourceVersionTests {
    @Test func replacingSamePathChangesIdentity() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("audio.caf")
        try Data([1, 2, 3]).write(to: file)
        let first = try WaveformSourceVersion.inspect(file)
        try Data([4, 5, 6, 7]).write(to: file, options: .atomic)
        let second = try WaveformSourceVersion.inspect(file)
        #expect(first.path == second.path)
        #expect(first != second)
    }

    @Test func maxPyramidAccountsForRetainedStorage() {
        let waveform = MusicWaveform(peaks: [0.2, 0.7, 0, 0.3], secondsPerBin: 0.1, duration: 0.4)
        #expect(waveform.storageBytes == 7 * MemoryLayout<Float>.stride)
        #expect(abs(waveform.peak(from: 0, to: 0.4) - 0.7) < 0.0001)
    }
}
