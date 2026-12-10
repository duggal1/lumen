import Foundation
import Testing
@testable import LumenUI

// A14 — design-token cohesion + inspector consolidation guards.
//
// Identity law (readme.md "Design language"): neutral black, bright blue and
// light blue. The timeline accent is the bright-blue accent; signal orange
// must not re-enter the token file, and the legacy `Ramp.orange` strip name
// must stay an alias of the blue ramp. Source scans are used because
// `Color` values are appearance-dynamic; each scan first proves its file
// exists so a missing file fails loudly instead of passing vacuously.

private func dtRepoRoot() -> URL {
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()   // Tests/LumenTests
        .deletingLastPathComponent()   // Tests
        .deletingLastPathComponent()   // package root
}

private func dtRead(_ relative: String) throws -> String {
    let url = dtRepoRoot().appendingPathComponent(relative)
    return try String(contentsOf: url, encoding: .utf8)
}

private func dtLine(containing needle: String, in source: String) -> String? {
    source.split(separator: "\n").map(String.init).first { $0.contains(needle) }
}

@Test func timelineAccentIsTheDocumentedBrightBlue() throws {
    let design = try dtRead("Sources/LumenUI/DesignSystem.swift")
    #expect(design.contains("enum Tok"), "token enum missing; scan is vacuous")

    let timelineLine = try #require(dtLine(containing: "static let timelineAccent", in: design))
    // The Tok accent (an earlier NSColor `accent` in Ramp expresses the same
    // two steps as decimal fractions, so match the Color token line itself).
    let accentLine = try #require(dtLine(containing: "static let accent = Color(", in: design))
    #expect(timelineLine.contains("0x0067D5") && timelineLine.contains("0x46A4FF"),
            "timelineAccent must be bright blue 0067D5/46A4FF, got: \(timelineLine.trimmingCharacters(in: .whitespaces))")
    #expect(accentLine.contains("0x0067D5") && accentLine.contains("0x46A4FF"),
            "accent changed unexpectedly; re-check this guard: \(accentLine.trimmingCharacters(in: .whitespaces))")

    let zoomTextLine = try #require(dtLine(containing: "static let zoomText", in: design))
    #expect(zoomTextLine.contains("0x0057B8") && zoomTextLine.contains("0xA7DFFF"),
            "zoomText must be the blue accentText step, got: \(zoomTextLine.trimmingCharacters(in: .whitespaces))")
    #expect(dtLine(containing: "static let tap =", in: design)?.contains("Ramp.blue") == true,
            "tap must read the blue ramp")
    #expect(dtLine(containing: "static let tapText", in: design)?.contains("Ramp.blue") == true,
            "tapText must read the blue ramp")
}

@Test func noSignalOrangeHexRemainsInTokenFile() throws {
    let design = try dtRead("Sources/LumenUI/DesignSystem.swift")
    #expect(design.contains("static let timelineAccent"), "token file changed shape; scan is vacuous")
    let orangeHexes = ["0xF05A00", "0xFF6A00", "0xBF3F00", "0xFF8A3D", "0xFFEDD5",
                       "0xFDBA74", "0x7C2D12", "0x431407", "0x9A3412", "0xFFA14D", "0xC2410C"]
    let lower = design.lowercased()
    for hex in orangeHexes {
        #expect(!lower.contains(hex.lowercased()),
                "\(hex) (signal orange) re-entered DesignSystem.swift; timeline identity is bright blue")
    }
}

@Test func legacyOrangeRampNameStaysAliasedToBlueRamp() throws {
    let design = try dtRead("Sources/LumenUI/DesignSystem.swift")
    let orangeLine = try #require(dtLine(containing: "static let orange", in: design))
    #expect(orangeLine.contains("= blue"),
            "Ramp.orange must alias Ramp.blue so StripInk consumers inherit the blue identity: \(orangeLine.trimmingCharacters(in: .whitespaces))")
    #expect(Ramp.orange.count == Ramp.blue.count && Ramp.blue.count == 5,
            "blue ramp shape changed: orange=\(Ramp.orange.count) blue=\(Ramp.blue.count)")
}

@Test func noColorHexLiteralsInInspectorOutsideTokenFile() throws {
    let inspector = try dtRead("Sources/LumenUI/Inspector.swift")
    #expect(inspector.contains("struct Inspector"), "Inspector.swift missing; scan is vacuous")
    // UI chrome hex belongs in DesignSystem.swift only. The single allowed
    // 0x literal is the RGBA data default (transparent-white ripple reset),
    // a model value rather than a chrome colour.
    for (index, line) in inspector.split(separator: "\n").map(String.init).enumerated() {
        #expect(!line.contains("Color(light:") && !line.contains("Color(hex:"),
                "Inspector.swift:\(index + 1) hard-codes a chrome colour outside the token file: \(line.trimmingCharacters(in: .whitespaces))")
    }
    let hexLiterals = inspector.components(separatedBy: "0x").count - 1
    #expect(hexLiterals == 1 && inspector.contains("RGBA(0xFFFFFF, a: 0)"),
            "expected exactly the one RGBA data default, found \(hexLiterals) hex literals in Inspector.swift")
}

@Test func inspectorRailIsSixGroupsCoveringAllTenDestinations() {
    #expect(Inspector.Tab.allCases.count == 10,
            "Tab cases are a persisted/external contract (lumen.inspector.tab); consolidation must group, not delete")
    #expect(Inspector.RailGroup.allCases.count == 6,
            "rail must consolidate 10 destinations into 6 stops, got \(Inspector.RailGroup.allCases.count)")
    let covered = Inspector.RailGroup.allCases.flatMap(\.tabs)
    #expect(Set(covered) == Set(Inspector.Tab.allCases),
            "every Tab destination must remain reachable inside a rail group; groups=\(covered)")
    #expect(Inspector.RailGroup.of(.tools) == .motion)
    #expect(Inspector.RailGroup.of(.timeline) == .motion)
    #expect(Inspector.RailGroup.of(.audio) == .pointerSound)
    #expect(Inspector.RailGroup.of(.music) == .pointerSound)
    #expect(Inspector.RailGroup.of(.captions) == .cameraText)
    #expect(Inspector.RailGroup.of(.export) == .export)
    #expect(Inspector.RailGroup.motion.primary == .tools)
    #expect(Inspector.RailGroup.pointerSound.primary == .cursor)
}

@Test func inspectorRailKeepsReduceMotionAndEveryControlSurvives() throws {
    let inspector = try dtRead("Sources/LumenUI/Inspector.swift")
    #expect(inspector.contains("StudioRailItem"), "rail item missing; scan is vacuous")
    #expect(inspector.contains("reduceMotion ? nil : StudioInk.route"),
            "rail tab switches must stay Reduce-Motion aware (nil animation when reduceMotion is on)")
    #expect(inspector.contains("Inspector.RailGroup.allCases"),
            "rail must iterate the six groups, not the ten destinations")

    // Every control title present before consolidation must still be in
    // Inspector.swift (consolidation groups pages; it hides nothing).
    let survivingTitles = [
        "3D motion", "Add highlight", "Add title", "Auto framing", "Auto zoom",
        "Avoid cursor", "Background", "Blur", "Border", "Brightness",
        "Browser framing", "Canvas", "Captions", "Choose click sound",
        "Click color", "Click effect", "Click intensity", "Clipboard",
        "Composition", "Constant size", "Content crop", "Contrast", "Copy",
        "Corner", "Cut", "Detail", "Detect sensitive data", "Duplicate",
        "Font", "Frame", "Hide during silence", "Hide when idle",
        "Import clip", "Import image", "Keyboard", "Keyboard level",
        "Layout", "Looks", "Loop cursor", "Main lane", "Masks", "Mirror",
        "Motion speed", "Mouse clicks", "No camera track in this recording.",
        "Opacity", "Original color", "Original ripple", "Padding", "Paste",
        "Pixel size", "Pointer", "Pointer color", "Remove", "Remove fillers",
        "Ripple", "Ripple delete", "Sensitivity", "Shadow", "Shape", "Size",
        "Smoothing", "Smoothness", "Snap", "Sound effects",
        "Split at playhead", "Split recording", "Studio Audio", "Style",
        "System level", "Text", "Titles", "Transcript",
        "Transcript appears after speech analysis finishes.", "Video corners",
        "Video polish", "Video size", "Voice level", "Weight", "Zoom amount"
    ]
    #expect(survivingTitles.count >= 75, "title inventory truncated; guard would be vacuous")
    for title in survivingTitles {
        #expect(inspector.contains("\"\(title)\""),
                "control \"\(title)\" disappeared during inspector consolidation")
    }
}
