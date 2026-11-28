import Foundation
import Testing
import LumenCore
import LumenProject

@Suite struct MediaDependencyTests {
    @Test func siblingReferencePreventsRawDeletion() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let a = try ProjectBundle.create(named: "A", in: root)
        let b = try ProjectBundle.create(named: "B", in: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = SourceInfo(width: 1920, height: 1080, fps: 60, duration: 5, backingScale: 1, originX: 0, originY: 0)
        let meta = ProjectMeta(name: "test", source: source, clock: RecordingClock())
        try Data([1]).write(to: a.screenURL)
        _ = try a.save(ProjectFile(meta: meta, timeline: Timeline(duration: 5)))
        var t = Timeline(duration: 5)
        t.clips = [TimelineClip(path: a.screenURL.path, duration: 5, start: 5)]
        _ = try b.save(ProjectFile(meta: meta, timeline: t))
        #expect(!MediaDependencies.canRemove(bundle: a))
        #expect(RawFootageSweep.deleteRaw(in: a).isEmpty)
        #expect(FileManager.default.fileExists(atPath: a.screenURL.path))
        t.clips = []
        _ = try b.save(ProjectFile(meta: meta, timeline: t))
        #expect(MediaDependencies.canRemove(bundle: a))
    }
}
