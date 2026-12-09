import Foundation
import Testing
import CoreGraphics
import LumenCore
@testable import LumenControl

/// A18 — screen-only completion on the agent-facing surfaces.
///
/// A17 deleted the Window/Area capture modes from the app UI and capture
/// stack. These tests pin the same law where agents and scripts reach in:
/// `RecordingTargetKind` has exactly one case, legacy JSON migrates instead
/// of crashing, `record_start` REFUSES window/region loudly (never silently
/// records the wrong thing), and the CLI/runtime sources stay free of the
/// removed modes (grep gate over the real files).
@Suite struct ScreenOnlyAgentSurfaceTests {

    private func decodeTarget(_ json: String) throws -> RecordingTarget {
        try JSONDecoder().decode(RecordingTarget.self, from: Data(json.utf8))
    }

    // MARK: - Legacy decode migration (never crash, never guess a window)

    @Test func legacyWindowTargetJSONMigratesToDisplay() throws {
        let t = try decodeTarget(#"{"kind":"window","bundle_id":"com.apple.TextEdit","window_id":7,"rect":{"x":0,"y":0,"width":10,"height":10}}"#)
        #expect(t.kind == .display)
        #expect(t.displayID == nil)
    }

    @Test func legacyRegionTargetJSONMigratesToDisplay() throws {
        // `displayID` is the legacy synthesized key (RecordingTarget never
        // had custom CodingKeys); `rect` was the region payload, now ignored.
        let t = try decodeTarget(#"{"kind":"region","displayID":3,"rect":{"x":0,"y":0,"width":10,"height":10}}"#)
        #expect(t.kind == .display)
        #expect(t.displayID == 3)
    }

    @Test func hostileKindValuesMigrateToDisplay() throws {
        for raw in ["\"bogus\"", "\"\"", "42", "null"] {
            let t = try decodeTarget("{\"kind\": \(raw)}")
            #expect(t.kind == .display, "kind \(raw) decoded as \(t.kind)")
        }
    }

    @Test func targetEncodesDisplayOnlyShape() throws {
        let data = try JSONEncoder().encode(RecordingTarget(kind: .display, displayID: 9))
        let json = String(decoding: data, as: UTF8.self)
        #expect(json.contains("\"display\""), "\(json)")
        #expect(!json.contains("window"), "\(json)")
        #expect(!json.contains("rect"), "\(json)")
        #expect(!json.contains("bundle"), "\(json)")
    }

    @Test func kindHasExactlyOneCase() {
        #expect(RecordingTargetKind.allCases == [.display])
    }

    // MARK: - record_start refusals (typed, loud, before any recording)

    private func decodeInput(_ json: String) throws -> RecordStartInput {
        try JSONDecoder().decode(RecordStartInput.self, from: Data(json.utf8))
    }

    private func expectRefusal(_ json: String, _ label: String) throws {
        let input = try decodeInput(json)
        do {
            _ = try input.validatedTarget()
            Issue.record("\(label): expected refusal, got a target")
        } catch let error as ToolError {
            #expect(error.code == "INVALID_ARGUMENTS", "\(label): \(error.code) \(error.hint)")
            #expect(error.hint.contains("removed"), "\(label): \(error.hint)")
        }
    }

    @Test func recordStartRefusesWindowTarget() throws {
        try expectRefusal(#"{"target":"window","bundle_id":"com.apple.TextEdit"}"#, "window")
    }

    @Test func recordStartRefusesRegionTarget() throws {
        try expectRefusal(#"{"target":"region","region_x":0.1,"region_width":0.5}"#, "region")
    }

    @Test func recordStartRefusesLegacyFieldsOnDisplayTarget() throws {
        try expectRefusal(#"{"target":"display","window_id":7}"#, "window_id")
        try expectRefusal(#"{"target":"display","bundle_id":"com.apple.TextEdit"}"#, "bundle_id")
        try expectRefusal(#"{"target":"display","region_x":0.25}"#, "region_x")
        try expectRefusal(#"{"target":"display","region_height":0.5}"#, "region_height")
    }

    @Test func recordStartRefusesUnknownTarget() throws {
        try expectRefusal(#"{"target":"desktop"}"#, "unknown")
    }

    @Test func recordStartDisplayDefaultsAreAccepted() throws {
        // Omitted target and explicit display both mean the main display.
        for json in ["{}", #"{"target":"display"}"#, #"{"target":"display","display_id":0}"#,
                     #"{"target":"display","window_id":0,"region_x":0,"region_width":1}"#] {
            let t = try decodeInput(json).validatedTarget()
            #expect(t.kind == .display, "\(json)")
            #expect(t.displayID == CGMainDisplayID(), "\(json)")
        }
        let named = try decodeInput(#"{"target":"display","display_id":5}"#).validatedTarget()
        #expect(named.displayID == 5)
    }

    // MARK: - Grep gate over the real sources

    /// Reads a Sources file relative to this test file (#filePath), so the
    /// gate checks the tree that actually compiled.
    private func source(_ relative: String) throws -> String {
        let testFile = URL(fileURLWithPath: #filePath)
        let root = testFile.deletingLastPathComponent()   // Tests/LumenTests
            .deletingLastPathComponent()                  // Tests
            .deletingLastPathComponent()                  // repo root
        let url = root.appendingPathComponent(relative)
        return try String(contentsOf: url, encoding: .utf8)
    }

    @Test func agentRuntimeHasNoWindowRegionTargetSurface() throws {
        let src = try source("Sources/LumenCore/AgentRuntime.swift")
        // Only the RecordingTarget section (before RecordingOptions) is gated:
        // IntentFrame legitimately carries windowID provenance further down.
        let head = src.components(separatedBy: "RecordingOptions").first ?? src
        #expect(!head.contains("case display, window"), "removed kinds still declared")
        #expect(!head.contains("bundleID"), "RecordingTarget still carries bundleID")
        #expect(!head.contains("public var windowID"), "RecordingTarget still carries windowID")
        #expect(!head.contains("public var rect"), "RecordingTarget still carries rect")
    }

    @Test func recordToolsBuildNoWindowRegionTargets() throws {
        let src = try source("Sources/LumenControl/Tools+Record.swift")
        for banned in ["target.kind = .window", "target.kind = .region", "target.bundleID", "target.rect"] {
            #expect(!src.contains(banned), "Tools+Record still contains \(banned)")
        }
        let demo = try source("Sources/LumenControl/Tools+Demo.swift")
        #expect(!demo.contains("kind: .window"), "Tools+Demo still builds window targets")
        #expect(!demo.contains("kind: .region"), "Tools+Demo still builds region targets")
    }

    @Test func cliAndAppRuntimeEmitNoWindowRegionTargets() throws {
        let cli = try source("Sources/LumenCLI/PipelineCommands.swift")
        for banned in ["window_id", "region_x", "region_y", "region_width", "region_height"] {
            #expect(!cli.contains(banned), "PipelineCommands still emits \(banned)")
        }
        let runtime = try source("Sources/LumenUI/AppRuntime.swift")
        #expect(!runtime.contains(".kind == .window"), "AppRuntime still resolves window targets")
        #expect(!runtime.contains("bundleID"), "AppRuntime still resolves targets by bundle id")
    }
}
