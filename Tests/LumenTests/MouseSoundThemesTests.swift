import Testing
import Foundation
import LumenCore
import LumenProject
import LumenDirector
import LumenAudio

/// Drafted acceptance tests for mouse sound themes (plan §9.3-9.4, Track 8).
/// Engine tests use synthetic in-memory takes so they run before Track 7's
/// bundled files land; the one bundled-manifest test below is the gate that
/// requires those files (Track 7 co-requisite).

private func syntheticLibrary() -> MouseSoundLibrary {
    var library = MouseSoundLibrary()
    library.takes[.recorded] = [
        .click: KeyTake(id: "recorded/click", samples: [0.5, -0.25, 0.125]),
        .release: KeyTake(id: "recorded/release", samples: [0.25, 0.5]),
        .dragRelease: KeyTake(id: "recorded/dragRelease", samples: [-0.5, 0.25, 0.375]),
    ]
    library.takes[.soft] = [
        .click: KeyTake(id: "soft/click", samples: [0.125, 0.375, -0.0625]),
        .release: KeyTake(id: "soft/release", samples: [0.0625, -0.125]),
        .dragRelease: KeyTake(id: "soft/dragRelease", samples: [0.375, -0.375]),
    ]
    return library
}

private func zeroGain(_ theme: MouseSoundTheme) -> MouseSoundSettings {
    MouseSoundSettings(theme: theme, recordedGainDb: 0, softGainDb: 0)
}

@Test func themeSwitchChangesLaneSource() {
    let library = syntheticLibrary()
    let cue = [MouseSoundCue(t: 0, kind: .click, gainDb: 0)]
    let recorded = MouseSoundEngine.render(cues: cue, library: library,
                                           settings: zeroGain(.recorded), frames: 8, limiterCeiling: 1)
    let soft = MouseSoundEngine.render(cues: cue, library: library,
                                       settings: zeroGain(.soft), frames: 8, limiterCeiling: 1)
    #expect(Array(recorded.l.prefix(3)) == [0.5, -0.25, 0.125])
    #expect(Array(soft.l.prefix(3)) == [0.125, 0.375, -0.0625])
    #expect(recorded.l != soft.l, "switching theme must change the lane source")
    #expect(recorded.l.dropFirst(3).allSatisfy { $0 == 0 })
}

@Test func releaseAndDragReleaseUseDistinctRecordings() {
    let library = syntheticLibrary()
    let cues = [
        MouseSoundCue(t: 0, kind: .release, gainDb: 0),
        MouseSoundCue(t: 0.001, kind: .dragRelease, gainDb: 0),
    ]
    let out = MouseSoundEngine.render(cues: cues, library: library,
                                      settings: zeroGain(.recorded), frames: 96, limiterCeiling: 1)
    // Cross-check against independent single-kind renders: the combined lane
    // must contain each kind's own take at its own timestamp, not one file
    // standing in for both.
    let releaseOnly = MouseSoundEngine.render(cues: [cues[0]], library: library,
                                              settings: zeroGain(.recorded), frames: 96, limiterCeiling: 1)
    let dragOnly = MouseSoundEngine.render(cues: [cues[1]], library: library,
                                           settings: zeroGain(.recorded), frames: 96, limiterCeiling: 1)
    for i in out.l.indices {
        #expect(abs(out.l[i] - (releaseOnly.l[i] + dragOnly.l[i])) < 1e-6)
    }
}

@Test func offThemeRendersSilence() {
    let out = MouseSoundEngine.render(
        cues: [MouseSoundCue(t: 0, kind: .click, gainDb: 0)],
        library: syntheticLibrary(), settings: MouseSoundSettings(theme: .off),
        frames: 480, limiterCeiling: 1)
    #expect(out.l.count == 480 && out.l.allSatisfy { $0 == 0 })
    #expect(out.r.allSatisfy { $0 == 0 })
}

@Test func missingTakeIsSilentAndNeverSubstituted() {
    // Only the recorded theme is installed; asking for soft must stay silent
    // rather than playing the recorded file (plan §10: no substitution).
    var library = MouseSoundLibrary()
    library.takes[.recorded] = [.click: KeyTake(id: "recorded/click", samples: [0.5, 0.5])]
    let out = MouseSoundEngine.render(
        cues: [MouseSoundCue(t: 0, kind: .click, gainDb: 0)],
        library: library, settings: zeroGain(.soft), frames: 16, limiterCeiling: 1)
    #expect(out.l.allSatisfy { $0 == 0 })
}

@Test func perThemeGainClampsAndFallsBackToDocumentedDefaults() {
    var settings = MouseSoundSettings(theme: .recorded, recordedGainDb: 99, softGainDb: .nan)
    #expect(settings.gainDb(for: .recorded) == 6)
    #expect(settings.gainDb(for: .soft) == MouseSoundSettings.defaultSoftGainDb)
    #expect(settings.gainDb(for: .off) == nil)
    settings.setGainDb(-42, for: .soft)
    #expect(settings.gainDb(for: .soft) == MouseSoundSettings.gainRangeDb.lowerBound)
    settings.setGainDb(.infinity, for: .recorded)
    #expect(settings.gainDb(for: .recorded) == 6, "non-finite set must be ignored")
    // Theme gains are independent: changing soft never moves recorded.
    settings.setGainDb(-3, for: .soft)
    #expect(settings.gainDb(for: .recorded) == 6)
    #expect(settings.gainDb(for: .soft) == -3)
}

@Test func themeGainStagesUnderCueGain() {
    var settings = zeroGain(.recorded)
    settings.setGainDb(-6, for: .recorded)
    let out = MouseSoundEngine.render(
        cues: [MouseSoundCue(t: 0, kind: .click, gainDb: 0)],
        library: syntheticLibrary(), settings: settings, frames: 4, limiterCeiling: 1)
    let expected = Float(0.5 * pow(10.0, -6.0 / 20.0))
    #expect(abs(out.l[0] - expected) < 1e-6)
}

@Test func mouseRenderIsDeterministicRegardlessOfCueOrder() {
    let cues = [
        MouseSoundCue(t: 0.002, kind: .release, gainDb: 0),
        MouseSoundCue(t: 0.001, kind: .click, gainDb: 0),
        MouseSoundCue(t: 0.003, kind: .dragRelease, gainDb: 0),
    ]
    let forward = MouseSoundEngine.render(cues: cues, library: syntheticLibrary(),
                                          settings: zeroGain(.recorded), frames: 480, limiterCeiling: 1)
    let reversed = MouseSoundEngine.render(cues: Array(cues.reversed()), library: syntheticLibrary(),
                                           settings: zeroGain(.recorded), frames: 480, limiterCeiling: 1)
    #expect(forward.l == reversed.l && forward.r == reversed.r)
}

@Test func denseClickBurstNeverExceedsBusCeiling() {
    var library = MouseSoundLibrary()
    library.takes[.recorded] = [.click: KeyTake(id: "recorded/click", samples: [1, -1, 0.5, -0.5])]
    let cues = (0..<1000).map { MouseSoundCue(t: 0.01 + Double($0) * 0.001, kind: .click, gainDb: 0) }
    let out = MouseSoundEngine.render(cues: cues, library: library,
                                      settings: zeroGain(.recorded), frames: 2 * 48_000)
    #expect(out.l.allSatisfy { $0.isFinite && abs($0) <= 0.89 + 1e-6 })
    #expect(out.r.allSatisfy { $0.isFinite && abs($0) <= 0.89 + 1e-6 })
}

@Test func mouseSettingsCodableRoundTrip() throws {
    let settings = MouseSoundSettings(theme: .soft, recordedGainDb: -9, softGainDb: -20)
    let data = try JSONEncoder().encode(settings)
    let decoded = try JSONDecoder().decode(MouseSoundSettings.self, from: data)
    #expect(decoded == settings)
    let defaults = try JSONDecoder().decode(MouseSoundSettings.self, from: Data(#"{"theme":"off"}"#.utf8))
    #expect(defaults.theme == .off)
    #expect(defaults.gainDb(for: .recorded) == MouseSoundSettings.defaultRecordedGainDb)
}

@Test func bundledMouseThemeFilesAreManifestGatedCC0() throws {
    // Track 7 co-requisite: every mapped path must exist under Resources/Sounds
    // with a CC0 manifest row before this gate can pass (plan §9.1/§9.6).
    let manifestURL = try #require(BundledAudioAssets.sound(named: "manifest.json"))
    // Mouse theme files are manifest-listed under availableAssets (the
    // A08 candidates record), while the legacy catalogue lives in files[];
    // a CC0 row in either list gates the theme file.
    struct Manifest: Decodable { let files: [Entry]; let availableAssets: [Asset] }
    struct Entry: Decodable { let path: String; let license: String }
    struct Asset: Decodable { let file: String; let license: String }
    let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: manifestURL))
    let byPath = Dictionary(uniqueKeysWithValues:
        manifest.files.map { ($0.path, $0.license) } + manifest.availableAssets.map { ($0.file, $0.license) })
    for theme in MouseSoundTheme.allCases where theme != .off {
        for kind in MouseSoundEventKind.allCases {
            let name = try #require(theme.fileName(for: kind))
            #expect(BundledAudioAssets.sound(named: name) != nil, "\(name) not bundled")
            #expect(byPath[name] == "CC0 1.0", "\(name) missing CC0 manifest row")
        }
    }
}

@Test func mixerOffThemeIsBitIdenticalToClicksDisabled() throws {
    let source = SourceInfo(width: 640, height: 360, fps: 60, duration: 2,
                            backingScale: 1, originX: 0, originY: 0)
    var timeline = Timeline(duration: 2)
    timeline.audio.clickSounds = true
    timeline.audio.keySounds = false
    timeline.audio.micClean = false
    timeline = Director.derive(timeline, input: DirectorInput(
        events: [InputEvent(t: 0.5, kind: .down, x: 100, y: 100)], source: source), revision: 1)
    let cues = timeline.derived?.cues.filter { $0.kind == .click } ?? []
    #expect(!cues.isEmpty, "fixture must derive a click cue")

    let mixer = AudioMixer(mic: nil, micOffset: 0, system: nil, systemOffset: 0)
    mixer.mouseSoundLibrary = syntheticLibrary()
    mixer.mouseSoundSettings = zeroGain(.recorded)
    let withClicks = try #require(mixer.mix(timeline))

    mixer.mouseSoundSettings = MouseSoundSettings(theme: .off)
    let themedOff = try #require(mixer.mix(timeline))

    var clicksDisabled = timeline
    clicksDisabled.audio.clickSounds = false
    mixer.mouseSoundSettings = zeroGain(.recorded)
    let laneDisabled = try #require(mixer.mix(clicksDisabled))

    #expect(themedOff.l == laneDisabled.l && themedOff.r == laneDisabled.r,
            "Off must be bit-identical to the mix with the mouse lane removed")
    #expect(withClicks.l != themedOff.l, "Recorded theme must contribute its lane")
}
