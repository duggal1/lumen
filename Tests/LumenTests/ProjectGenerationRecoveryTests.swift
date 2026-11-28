import Foundation
import Testing
import LumenCore
import LumenProject

@Suite struct ProjectGenerationRecoveryTests {
    private func fixture() throws -> (ProjectBundle, ProjectFile) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let bundle = try ProjectBundle.create(named: "Recovery", in: root)
        let source = SourceInfo(width: 1920, height: 1080, fps: 60, duration: 5, backingScale: 2, originX: 0, originY: 0)
        return (bundle, ProjectFile(meta: ProjectMeta(name: "Recovery", source: source, clock: RecordingClock()), timeline: Timeline(duration: 5)))
    }

    @Test func corruptPrimaryRecoversValidatedPreviousGeneration() throws {
        let (bundle, initial) = try fixture()
        defer { try? FileManager.default.removeItem(at: bundle.url.deletingLastPathComponent()) }
        #expect(try bundle.save(initial, expectingRevision: 0) == 1)
        var edited = initial
        edited.meta.name = "second"
        #expect(try bundle.save(edited, expectingRevision: 1) == 2)
        let backup = try Data(contentsOf: bundle.previousProjectURL)
        let damaged = Data("{broken".utf8)
        try damaged.write(to: bundle.projectURL)
        let recovered = try bundle.loadGeneration()
        #expect(recovered.recovered)
        #expect(recovered.file.revision == 1)
        #expect(recovered.file.meta.name == "Recovery")
        #expect(try Data(contentsOf: bundle.projectURL) == damaged)
        #expect(try bundle.save(recovered.file, expectingRevision: 1) == 3)
        #expect(try Data(contentsOf: bundle.previousProjectURL) == backup)
        #expect(try !bundle.loadGeneration().recovered)
        #expect(throws: ProjectError.self) { try bundle.save(initial, expectingRevision: 2) }
    }

    @Test func missingPrimaryDoesNotEraseBackupOrResetRevision() throws {
        let (bundle, initial) = try fixture()
        defer { try? FileManager.default.removeItem(at: bundle.url.deletingLastPathComponent()) }
        _ = try bundle.save(initial)
        _ = try bundle.save(initial)
        try FileManager.default.removeItem(at: bundle.projectURL)
        #expect(try bundle.loadGeneration().recovered)
        #expect(throws: ProjectError.self) { try bundle.save(initial, expectingRevision: 0) }
        #expect(try bundle.save(initial, expectingRevision: 1) == 3)
    }
}
