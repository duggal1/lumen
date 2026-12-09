import SwiftUI
import AVFoundation
import LumenAudio

/// App-defaults persistence for mouse sound themes, following the
/// ExportSettings UserDefaults pattern. Project-scoped persistence lives in
/// `AudioPlan` (orchestrator-owned `Models.swift` patch requested by A08);
/// until that lands, the mixer reads `AudioMixer.mouseSoundSettings` and the
/// editor mounts this panel bound to a `MouseSoundSettings` value.
enum MouseSoundSettingsStore {
    static let key = "lumen.mouseSoundSettings.v1"

    static func load(defaults: UserDefaults = .standard) -> MouseSoundSettings {
        if let data = defaults.data(forKey: key),
           let value = try? JSONDecoder().decode(MouseSoundSettings.self, from: data) { return value }
        return MouseSoundSettings()
    }

    static func save(_ settings: MouseSoundSettings, defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(settings) { defaults.set(data, forKey: key) }
    }
}

/// Standalone mouse-sound theme panel (plan §9.3). Not mounted anywhere yet:
/// Track 14 / the orchestrator mounts it beside the cursor settings, bound to
/// the project's mouse settings. Audition is an independent AVAudioPlayer on
/// an explicit button tap only — scrubbing, seeking, and theme changes never
/// emit a sound, and audition never touches the transport (ClickSoundGrid
/// parity). The rendered lane itself plays only inside the deterministic
/// offline mix (see MouseSoundEngine in LumenAudio).
struct MouseSoundThemePanel: View {
    @Binding var settings: MouseSoundSettings
    @State private var player: AVAudioPlayer?
    @State private var playingTheme: MouseSoundTheme?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Mouse sounds").font(AppType.title).foregroundStyle(StudioInk.text)
            StudioSegments(sel: $settings.theme,
                           items: MouseSoundTheme.allCases.map { ($0, $0.title) })
            if settings.theme == .off {
                Text("Off — no mouse lane in preview or export.")
                    .font(AppType.caption).foregroundStyle(StudioInk.secondary)
            } else {
                StudioSliderRow(label: "\(settings.theme.title) volume", v: gainBinding,
                                range: MouseSoundSettings.gainRangeDb,
                                fmt: { "\(Int($0)) dB" }, live: true)
                HStack(spacing: 8) {
                    StudioButton(title: playingTheme == settings.theme ? "Playing…" : "Play",
                                 icon: "play.fill", kind: .quiet) {
                        audition(settings.theme)
                    }
                    .disabled(!themeSampleAvailable)
                    Spacer(minLength: 0)
                }
                if !themeSampleAvailable {
                    Text("Sample unavailable").font(AppType.caption).foregroundStyle(Tok.statusBad)
                }
            }
            if let error {
                Text(error).font(AppType.caption).foregroundStyle(Tok.statusBad)
            }
            Text("Rendered into the export mix from the recorded clicks. Scrubbing the timeline never triggers click sounds.")
                .font(AppType.caption).foregroundStyle(StudioInk.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onDisappear { stop() }
    }

    private var gainBinding: Binding<Double> {
        Binding(
            get: { settings.gainDb(for: settings.theme) ?? MouseSoundSettings.defaultRecordedGainDb },
            set: { settings.setGainDb($0, for: settings.theme) })
    }

    private var themeSampleAvailable: Bool {
        libraryTake(settings.theme) != nil
    }

    private func libraryTake(_ theme: MouseSoundTheme) -> KeyTake? {
        MouseSoundLibraryCache.shared.take(theme, .click)
    }

    private func audition(_ theme: MouseSoundTheme) {
        error = nil
        if playingTheme == theme, let audio = player, audio.isPlaying {
            audio.stop(); stop(); return
        }
        stop()
        guard let take = libraryTake(theme), !take.samples.isEmpty else {
            error = "Mouse sound sample is not bundled."; return
        }
        do {
            let audio = try AVAudioPlayer(data: Self.wav(take.samples))
            audio.volume = StudioAuditionMath.volume(db: settings.gainDb(for: theme) ?? -36)
            guard audio.play() else { error = "Could not play this sample."; return }
            player = audio; playingTheme = theme
        } catch { self.error = "Could not play this sample." }
    }

    private func stop() {
        player?.stop()
        player = nil; playingTheme = nil
    }

    /// Same 48 kHz mono WAV serialization as ClickSoundGrid, used solely for
    /// this independent audition player. No backend audio mutation.
    nonisolated private static func wav(_ pcm: [Float]) -> Data {
        var data = Data()
        func ascii(_ s: String) { data.append(contentsOf: s.utf8) }
        func u16(_ v: UInt16) { var little = v.littleEndian; withUnsafeBytes(of: &little) { data.append(contentsOf: $0) } }
        func u32(_ v: UInt32) { var little = v.littleEndian; withUnsafeBytes(of: &little) { data.append(contentsOf: $0) } }
        let byteCount = UInt32(pcm.count * 2)
        ascii("RIFF"); u32(36 + byteCount); ascii("WAVEfmt "); u32(16)
        u16(1); u16(1); u32(UInt32(AudioIO.fs)); u32(UInt32(AudioIO.fs) * 2); u16(2); u16(16)
        ascii("data"); u32(byteCount)
        for sample in pcm {
            let safe = sample.isFinite ? min(max(sample, -1), 1) : 0
            u16(UInt16(bitPattern: Int16((safe * 32767).rounded())))
        }
        return data
    }
}
