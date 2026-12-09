import Foundation
import Testing
import LumenCore
@testable import LumenControl

// A10 no-fallback slice (plan.md section 10): every test here drives a real
// surface and asserts the LOUD error path — missing required times, invented
// focus coordinates, a corrupt policy file, a rejected marker — instead of
// the silent default the census flagged. The registry-level cases fail
// before any project is touched, so no Metal/project fixture is needed.

private final class A10StubRuntime: LumenRuntime, @unchecked Sendable {
    var markerFailure: String?

    func runtimeStatus() async -> RuntimeStatus {
        RuntimeStatus(phase: "idle", paused: false, recording: false,
                      permissions: RuntimePermissions(), libraryPath: "/tmp/Lumen",
                      projects: 0, activeProjectPath: nil, version: "0.1.0")
    }
    func startRecording(_ target: RecordingTarget, options: RecordingOptions) async throws {}
    func stopRecording() async throws -> URL { URL(fileURLWithPath: "/tmp/x.lumen") }
    func pauseRecording() async throws {}
    func resumeRecording() async throws {}
    func addMarker(_ marker: CaptureMarker) async throws {
        if let markerFailure { throw RuntimeFailure(markerFailure) }
    }
    func activeRecordingBundle() async -> URL? { nil }
    func recordingLibrary() async -> [URL] { [] }
}

private struct A10Fixture {
    let directory: URL
    let registry: ToolRegistry
    let engine: Engine
    let policy: Policy
    let jobs: JobManager
    let audit: AuditLog
    let runtime: A10StubRuntime

    var context: ToolContext {
        ToolContext(engine: engine, policy: policy, jobs: jobs, audit: audit,
                    clientID: "a10-test", dryRun: false)
    }
}

private func makeA10Fixture() throws -> A10Fixture {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("lumen-a10-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let policy = Policy(fileURL: directory.appendingPathComponent("policy.json"))
    let jobs = JobManager()
    let audit = AuditLog(fileURL: directory.appendingPathComponent("audit.jsonl"))
    let runtime = A10StubRuntime()
    let engine = Engine(runtime: runtime, jobs: jobs, policy: policy)
    let registry = ToolRegistry()
    registry.registerVideoEditTools()
    return A10Fixture(directory: directory, registry: registry, engine: engine,
                      policy: policy, jobs: jobs, audit: audit, runtime: runtime)
}

private func a10Line(_ object: [String: Any]) throws -> String {
    let data = try JSONSerialization.data(withJSONObject: object)
    return String(decoding: data, as: UTF8.self)
}

private func a10Envelope(_ text: String) throws -> [String: Any] {
    try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
}

@Suite(.serialized)
struct NoFallbackControlTests {

    private func expectInvalidArguments(_ body: () async throws -> JSONValue) async {
        do {
            _ = try await body()
            Issue.record("Expected ToolError INVALID_ARGUMENTS")
        } catch let error as ToolError {
            #expect(error.code == "INVALID_ARGUMENTS", "got \(error.code): \(error.hint)")
        } catch {
            Issue.record("Expected ToolError INVALID_ARGUMENTS, got \(error)")
        }
    }

    // MARK: Video-edit tools no longer invent user input

    @Test func addCaptionWithoutStartAndEndIsInvalidNotFabricated() async throws {
        let f = try makeA10Fixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        // Neither start nor end: previously caption landed at 0...(start+2).
        await expectInvalidArguments {
            try await f.registry.call("add_caption", arguments: .object([
                "project_id": .string("p"), "text": .string("hi"),
            ]), context: f.context)
        }
        // Start without end: previously end was invented as start+2.
        await expectInvalidArguments {
            try await f.registry.call("add_caption", arguments: .object([
                "project_id": .string("p"), "text": .string("hi"), "start": .number(0.2),
            ]), context: f.context)
        }
    }

    @Test func splitClipWithoutAtIsInvalidNotStartSubstituted() async throws {
        let f = try makeA10Fixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        await expectInvalidArguments {
            try await f.registry.call("split_clip", arguments: .object([
                "project_id": .string("p"), "start": .number(0.5),
            ]), context: f.context)
        }
    }

    @Test func setZoomFixedOrElementWithoutBothCoordinatesIsInvalid() async throws {
        let f = try makeA10Fixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        // focus_x only: focus_y used to be silently centred at 0.5. The
        // project "p" does not exist, so INVALID_ARGUMENTS here proves the
        // focus request is validated before any engine/project work.
        await expectInvalidArguments {
            try await f.registry.call("set_zoom", arguments: .object([
                "project_id": .string("p"), "start": .number(0.1), "end": .number(0.5),
                "scale": .number(2), "focus_mode": .string("fixed"), "focus_x": .number(0.25),
            ]), context: f.context)
        }
        await expectInvalidArguments {
            try await f.registry.call("set_zoom", arguments: .object([
                "project_id": .string("p"), "start": .number(0.1), "end": .number(0.5),
                "scale": .number(2), "focus_mode": .string("element"), "focus_y": .number(0.75),
            ]), context: f.context)
        }
    }

    // MARK: MCP schema publication

    @Test func toolsListPublishesRealSchemasNotEmptyObjects() async throws {
        let f = try makeA10Fixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let server = MCPServer(registry: f.registry, engine: f.engine, policy: f.policy,
                               jobs: f.jobs, audit: f.audit)
        let out = try #require(await server.handle(try a10Line([
            "jsonrpc": "2.0", "id": 1, "method": "tools/list",
        ])))
        let json = try a10Envelope(out)
        let tools = try #require((json["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        let zoom = try #require(tools.first { $0["name"] as? String == "set_zoom" })
        let inputSchema = try #require(zoom["inputSchema"] as? [String: Any])
        #expect(inputSchema["properties"] as? [String: Any] != nil,
                "set_zoom must publish its real input schema, got \(String(describing: zoom["inputSchema"]))")
        let cut = try #require(tools.first { $0["name"] as? String == "cut_span" })
        let outputSchema = try #require(cut["outputSchema"] as? [String: Any])
        #expect(outputSchema["properties"] as? [String: Any] != nil,
                "cut_span must publish its real output schema")
    }

    // MARK: Policy fails closed on a corrupt file

    @Test func corruptPolicyFileIsPreservedAndGrantsStayDefaultDeny() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lumen-a10-policy-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("policy.json")
        let garbage = "not json {{{"
        try garbage.write(to: url, atomically: true, encoding: .utf8)

        let policy = Policy(fileURL: url)

        // The human-owned file is untouched (not overwritten with fresh
        // grants/a new token), and nothing beyond the read floor is granted.
        #expect(try String(contentsOf: url, encoding: .utf8) == garbage)
        #expect(!policy.allowed(.actuate, for: "anyone"))
        #expect(!policy.allowed(.edit, for: "anyone"))
        #expect(policy.grantedCapabilities(for: "anyone") == ["read"])
    }

    @Test func missingPolicyFilePersistsAndReloads() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lumen-a10-policy2-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("policy.json")

        let policy = Policy(fileURL: url)
        policy.grant(client: "a10-test", capabilities: ["read", "edit"])

        let reopened = Policy(fileURL: url)
        #expect(reopened.allowed(.edit, for: "a10-test"))
    }

    // MARK: Audit log round-trip (regression guard for the loud encode path)

    @Test func auditRecordIsWrittenAndReadable() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lumen-a10-audit-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let audit = AuditLog(fileURL: directory.appendingPathComponent("audit.jsonl"))
        audit.record(client: "a10-test", tool: "demo_tool",
                     arguments: .object(["project_id": .string("p1")]), ok: true)

        #expect(audit.recentLines().contains { $0.contains("demo_tool") })
    }

    // MARK: Marker sink surfaces failures

    @Test func markerSinkKeepsFailureInsteadOfSwallowingIt() async throws {
        let f = try makeA10Fixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let sink = EngineMarkerSink(engine: f.engine)
        let marker = CaptureMarker(id: "m1", label: "step", startHostSeconds: 0, endHostSeconds: 1)

        f.runtime.markerFailure = "sink boom"
        await sink.record(marker: marker)
        #expect(sink.lastFailure?.contains("sink boom") == true,
                "rejected marker must be recorded, got \(sink.lastFailure ?? "nil")")

        f.runtime.markerFailure = nil
        await sink.record(marker: marker)
        #expect(sink.lastFailure == nil, "a landed marker clears the failure")
    }
}
