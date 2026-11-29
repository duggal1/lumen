import Testing
import Foundation
import LumenAudio

@Test func bundledOriginalDemoScoresDecodeAsRealAudio() throws {
    for title in ["Signal Bloom", "Clear Horizon"] {
        let track = try #require(BundledAudioAssets.music.first { $0.title == title })
        #expect(track.url.pathExtension == "wav")
        let samples = try AudioIO.readMonoPrefix(track.url, seconds: 2)
        #expect(samples.count >= 48_000)
        #expect(samples.allSatisfy { $0.isFinite })
        #expect(samples.reduce(Float(0)) { max($0, abs($1)) } > 0.05)
    }
}
