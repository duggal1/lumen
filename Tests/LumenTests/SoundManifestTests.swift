import Testing
import Foundation
import CryptoKit
import LumenAudio

/// Draft mirror of Tools/sound-manifest/validate_sounds.py (Track 7): the
/// keyboard-map completeness gate in Swift test form. Missing-file silence is
/// the bug this kills — every mappable macOS keycode must resolve to a real
/// bundled file (recorded Sound-Library strike, or a documented class-pool
/// fallback for the 44 codes Sound-Library never recorded), and every
/// recorded key's up must be explicit single-strike rather than a fake release.

private struct SoundManifestDoc: Decodable {
    let schemaVersion: Int
    let files: [SoundManifestLegacyFile]
    let keyboardMap: SoundKeyboardMap
    let availableAssets: [SoundAvailableAsset]
    let excluded: [SoundExcludedEntry]
}

private struct SoundManifestLegacyFile: Decodable {
    let path: String
    let sha256: String
    let bytes: Int
    let license: String
    let releaseEvidence: String?
}

private struct SoundKeyboardMap: Decodable {
    let entries: [SoundKeyEntry]
}

private struct SoundKeyEntry: Decodable {
    let macKeyCode: Int
    let w3cCode: String?
    let down: SoundKeyPhase
    let up: SoundKeyPhase
    let license: String
}

private struct SoundKeyPhase: Decodable {
    let mode: String
    let file: String?
    let sha256: String?
    let bytes: Int?
    let sampleRate: Int?
    let channels: Int?
    let bitsPerSample: Int?
    let releaseEvidence: String?
}

private struct SoundAvailableAsset: Decodable {
    let id: String
    let file: String
    let sha256: String
    let bytes: Int
    let license: String
    let intendedFor: String
}

private struct SoundExcludedEntry: Decodable {
    let id: String
    let reason: String
}

private func loadSoundManifest() throws -> (doc: SoundManifestDoc, licenses: String, root: URL) {
    let manifestURL = try #require(BundledAudioAssets.sound(named: "manifest.json"))
    let doc = try JSONDecoder().decode(SoundManifestDoc.self, from: Data(contentsOf: manifestURL))
    let root = manifestURL.deletingLastPathComponent()
    let licenses = try String(contentsOf: root.appendingPathComponent("LICENSES.md"), encoding: .utf8)
    return (doc, licenses, root)
}

private func sha256Hex(of data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

/// macOS keycode -> W3C code, parsed from the single source of truth in
/// TypingPacks.swift so this gate cannot drift from the loader's table.
private func macToW3CFromSource() throws -> [Int: String] {
    let here = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let swift = try String(contentsOf: here.appendingPathComponent("Sources/LumenAudio/TypingPacks.swift"),
                           encoding: .utf8)
    guard let start = swift.range(of: "public static let macToMechvibes"),
          let end = swift.range(of: "public static let mechvibesToMac") else {
        Issue.record("macToMechvibes table not found in TypingPacks.swift")
        return [:]
    }
    var table: [Int: String] = [:]
    // Comment lines must be stripped first: the entry following a "//" group
    // comment otherwise lands in a chunk whose key text is unparseable and
    // is silently dropped (7 entries — one per comment group — were lost).
    let uncommented = swift[start.lowerBound..<end.lowerBound]
        .components(separatedBy: "\n")
        .filter { !$0.contains("//") }
        .joined(separator: "\n")
    // Start after the literal's opening bracket (`= [`, not the `[Int:
    // String]` type bracket): the first entry shares a comma-chunk with the
    // `public static let ... = [` header, whose colon makes the naive key
    // parse fail and silently drops keycode 0.
    guard let bracket = uncommented.range(of: "= [") else { return [:] }
    let body = uncommented[bracket.upperBound...]
    for chunk in body.components(separatedBy: ",") {
        let parts = chunk.split(separator: ":", maxSplits: 1)
        guard parts.count == 2,
              let code = Int(parts[0].trimmingCharacters(in: .whitespacesAndNewlines)),
              let name = parts[1].trimmingCharacters(in: .whitespacesAndNewlines.union(.init(charactersIn: "\"")))
                  .split(separator: "\"").first.map(String.init), !name.isEmpty else { continue }
        table[code] = name
    }
    return table
}

@Test func soundManifestCoversEveryMappableKeycode() throws {
    let (doc, _, _) = try loadSoundManifest()
    #expect(doc.schemaVersion >= 3)
    var required = try macToW3CFromSource()
    required[63] = "Fn" // no W3C code; KeyClass.forCode(63) == .modifier
    #expect(required.count == 105, "expected 104 macToMechvibes codes + Fn, parsed \(required.count)")
    let codes = doc.keyboardMap.entries.map(\.macKeyCode)
    #expect(Set(codes).count == codes.count, "duplicate macKeyCode entries")
    #expect(Set(required.keys).isSubset(of: Set(codes)),
            "unmapped keycodes would be silent: \(Set(required.keys).subtracting(codes))")
}

@Test func recordedKeysAreExactAndSingleStrike() throws {
    let (doc, licenses, _) = try loadSoundManifest()
    let recorded = doc.keyboardMap.entries.filter { $0.down.mode == "recorded" }
    #expect(recorded.count == 61, "expected 61 Sound-Library strikes, got \(recorded.count)")
    for entry in recorded {
        #expect(entry.license == "CC0 1.0", "mac \(entry.macKeyCode) not CC0")
        #expect(entry.up.mode == "single-strike" && entry.up.file == nil,
                "mac \(entry.macKeyCode): recorded up must be explicit single-strike, not an invented release")
        let file = try #require(entry.down.file)
        #expect(file.hasPrefix("keyboard/key-"))
        #expect(licenses.contains("`\(file)`"), "\(file) missing from LICENSES.md")
    }
}

@Test func everyMappedFileExistsWithMatchingHash() throws {
    let (doc, _, _) = try loadSoundManifest()
    for entry in doc.keyboardMap.entries {
        for phase in [entry.down, entry.up] where phase.file != nil {
            let url = try #require(BundledAudioAssets.sound(named: phase.file!),
                                   "mac \(entry.macKeyCode): missing \(phase.file!)")
            let data = try Data(contentsOf: url)
            #expect(sha256Hex(of: data) == phase.sha256,
                    "mac \(entry.macKeyCode): \(phase.file!) hash mismatch")
            #expect(data.count == phase.bytes, "mac \(entry.macKeyCode): \(phase.file!) byte count mismatch")
        }
        if entry.down.mode == "recorded" {
            #expect(entry.down.sampleRate == 48_000 && entry.down.channels == 1 && entry.down.bitsPerSample == 16,
                    "mac \(entry.macKeyCode): recorded strike is not 48 kHz mono PCM16")
        }
    }
}

@Test func fallbackKeysUseVerifiedClassPoolOnly() throws {
    let (doc, _, _) = try loadSoundManifest()
    let legacy = Dictionary(uniqueKeysWithValues: doc.files.map { ($0.path, $0) })
    let fallbacks = doc.keyboardMap.entries.filter { $0.down.mode == "class-fallback" }
    #expect(fallbacks.count == 44, "expected 44 class-fallback codes, got \(fallbacks.count)")
    for entry in fallbacks {
        let down = try #require(legacy[entry.down.file ?? ""])
        #expect(down.sha256 == entry.down.sha256)
        let upFile = try #require(entry.up.file)
        #expect(entry.up.mode == "class-fallback")
        #expect(legacy[upFile]?.releaseEvidence == "detected-secondary-transient",
                "mac \(entry.macKeyCode): fallback up \(upFile) lacks measured release evidence")
    }
}

@Test func legacyCatalogueAndMouseCandidatesStayLicensed() throws {
    let (doc, licenses, _) = try loadSoundManifest()
    #expect(doc.files.count == 82)
    for file in doc.files {
        #expect(file.license == "CC0 1.0", "\(file.path) is not CC0")
        #expect(licenses.contains("`\(file.path)`"), "\(file.path) missing from LICENSES.md")
    }
    #expect(doc.availableAssets.count >= 3, "A08 mouse candidates missing")
    for asset in doc.availableAssets {
        #expect(asset.license == "CC0 1.0")
        #expect(asset.intendedFor.contains("A08"), "\(asset.file) not labelled as an A08 candidate")
        let url = try #require(BundledAudioAssets.sound(named: asset.file))
        #expect(sha256Hex(of: try Data(contentsOf: url)) == asset.sha256)
        #expect(licenses.contains("`\(asset.file)`"), "\(asset.file) missing from LICENSES.md")
    }
    #expect(!doc.excluded.isEmpty && doc.excluded.allSatisfy { !$0.reason.isEmpty },
            "licence-excluded preview-only list must stay documented")
    #expect(licenses.contains("Modern keyboard"), "excluded Modern keyboard preview must stay documented")
}

@Test func bundledSoundSizeStaysWithinBudget() throws {
    let (doc, _, _) = try loadSoundManifest()
    var total = doc.files.reduce(0) { $0 + $1.bytes }
    total += doc.keyboardMap.entries.filter { $0.down.mode == "recorded" }.compactMap(\.down.bytes).reduce(0, +)
    total += doc.availableAssets.reduce(0) { $0 + $1.bytes }
    #expect(total <= 5 * 1024 * 1024, "Resources/Sounds WAV payload exceeds 5 MiB: \(total)")
}
