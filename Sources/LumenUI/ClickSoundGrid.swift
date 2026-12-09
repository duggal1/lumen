import SwiftUI
import AVFoundation
import LumenProject
import LumenAudio

/// The preview player is scoped to this picker. Audition never writes a project
/// edit, enables sound effects, or changes the program transport.
struct ClickSoundGrid: View {
    let selected: ClickSound
    let onChoose: (ClickSound) -> Void
    @Binding var gainDb: Double
    @State private var previewGainDb = -3.0

    private struct Sample: Sendable {
        let data: Data
        let peaks: [Float]
    }
    @State private var samples: [ClickSound: Sample] = [:]
    @State private var active: ClickSound?
    @State private var player: AVAudioPlayer?
    @State private var playing = false
    @State private var progress = 0.0
    @State private var ready = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Click sounds").font(AppType.title).foregroundStyle(StudioInk.text)
            StudioSliderRow(label: "Click volume", v: $gainDb, range: -36...6, fmt: { "\(Int($0)) dB" }, live: true)
            StudioSliderRow(label: "Preview volume", v: $previewGainDb, range: -48...0, fmt: { "\(Int($0)) dB" }, live: true)
            if !ready { Text("Preparing samples…").font(AppType.caption).foregroundStyle(StudioInk.secondary) }
            if let error { Text(error).font(AppType.caption).foregroundStyle(Tok.statusBad) }
            LazyVStack(spacing: 8) {
                ForEach(ClickSound.activeCollection, id: \.self) { tile($0) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task {
            let loaded = await Task.detached(priority: .utility) {
                let bank = SFXBank()
                var result: [ClickSound: Sample] = [:]
                for sound in ClickSound.activeCollection {
                    let pcm = bank.render(.click, clickTone: sound).samples
                    guard !pcm.isEmpty else { continue }
                    result[sound] = Sample(data: Self.wav(pcm), peaks: Self.combed(pcm, buckets: 48))
                }
                return result
            }.value
            guard !Task.isCancelled else { return }
            samples = loaded; ready = true
        }
        .onChange(of: previewGainDb) { _, value in player?.volume = StudioAuditionMath.volume(db: value) }
        .task(id: playing ? active : nil) {
            guard playing else { return }
            while !Task.isCancelled, let audio = player, playing {
                guard audio.isPlaying else { stop(); return }
                progress = StudioAuditionMath.fraction(time: audio.currentTime, duration: audio.duration)
                do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
            }
        }
        .onDisappear { stop() }
    }

    private func tile(_ sound: ClickSound) -> some View {
        let isSelected = sound == selected.activeTone
        let isActive = sound == active
        let isPlaying = isActive && playing
        let available = samples[sound] != nil
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(sound.title).font(AppType.label).foregroundStyle(StudioInk.text).lineLimit(1)
                Spacer(minLength: 4)
                if isSelected {
                    PixelSymbol("checkmark", size: 11).foregroundStyle(StudioInk.bright)
                    Text("In use").font(AppType.caption).foregroundStyle(StudioInk.secondary)
                }
            }
            WaveformPeaks(peaks: samples[sound]?.peaks ?? [], tint: StudioInk.bright,
                          played: isActive ? progress : nil)
                .frame(height: 38)
            HStack(spacing: 8) {
                StudioButton(title: isPlaying ? "Pause" : "Play", icon: isPlaying ? "pause.fill" : "play.fill", kind: .quiet) {
                    audition(sound)
                }.disabled(!available)
                Spacer(minLength: 0)
                StudioButton(title: isSelected ? "In use" : "Use", icon: isSelected ? "checkmark" : "plus",
                             kind: .secondary) { onChoose(sound) }
                    .disabled(isSelected || !available)
            }
            if ready && !available {
                Text("Sample unavailable").font(AppType.caption).foregroundStyle(StudioInk.secondary)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(isActive ? StudioInk.selected : StudioInk.well))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(sound.title)
    }

    private func audition(_ sound: ClickSound) {
        error = nil
        if active == sound, let audio = player {
            if playing {
                audio.pause()
                progress = StudioAuditionMath.fraction(time: audio.currentTime, duration: audio.duration)
                playing = false
            } else if audio.play() { playing = true }
            else { stop(); error = "Could not resume this sample." }
            return
        }
        stop()
        guard let sample = samples[sound] else { return }
        do {
            let audio = try AVAudioPlayer(data: sample.data)
            audio.volume = StudioAuditionMath.volume(db: previewGainDb)
            guard audio.play() else { error = "Could not play this sample."; return }
            player = audio; active = sound; playing = true
        } catch { self.error = "Could not play this sample." }
    }

    private func stop() {
        player?.stop()
        player = nil; active = nil; playing = false; progress = 0
    }

    /// Same 48 kHz mono source samples as the render bank, serialized solely
    /// for an independent AVAudioPlayer audition. No backend audio mutation.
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

    nonisolated static func combed(_ pcm: [Float], buckets: Int) -> [Float] {
        guard !pcm.isEmpty, buckets > 0 else { return [] }
        let peak = pcm.reduce(Float(0)) { max($0, $1.isFinite ? abs($1) : 0) }
        guard peak > 0.0001 else { return [] }
        return (0..<buckets).map { b in
            let lo = b * pcm.count / buckets, hi = min(pcm.count, max(lo + 1, (b + 1) * pcm.count / buckets))
            return pcm[lo..<hi].reduce(Float(0)) { max($0, $1.isFinite ? abs($1) : 0) } / peak
        }
    }
}

/// Symmetric, quantized cells from real peaks. Played columns follow the
/// actual preview clock. No procedural amplitude or animation when idle.
struct WaveformPeaks: View {
    let peaks: [Float]
    var tint: Color
    var played: Double? = nil
    var hue: Int = 0

    var body: some View {
        Canvas { c, size in
            guard !peaks.isEmpty else { return }
            let pitch: CGFloat = 4, cell: CGFloat = 3
            guard size.width >= pitch, size.height >= pitch * 2 else { return }
            let cols = max(1, Int(size.width / pitch))
            let steps = max(1, Int(size.height / (pitch * 2)))
            let mid = floor(size.height / 2)
            let playedColumn = played.map { min(cols, max(0, Int(min(max($0.isFinite ? $0 : 0, 0), 1) * Double(cols)))) }
            let origin = floor((size.width - CGFloat(cols) * pitch) / 2)
            for col in 0..<cols {
                let a = col * peaks.count / cols
                let b = min(peaks.count, max(a + 1, (col + 1) * peaks.count / cols))
                let peak = peaks[a..<b].reduce(Float(0)) { max($0, $1.isFinite ? abs($1) : 0) }
                let height = Int((sqrt(min(peak, 1)) * Float(steps)).rounded())
                let opacity: Double = playedColumn.map { col < $0 ? 1 : 0.48 } ?? 1
                let color = Color(hex: StudioPixelPalette.ramp(hue).mid).opacity(opacity)
                if height == 0 {
                    c.fill(Path(CGRect(x: origin + CGFloat(col) * pitch, y: mid, width: cell, height: 1)),
                           with: .color(color.opacity(0.55)), style: FillStyle(antialiased: false))
                } else {
                    for row in -height..<height {
                        c.fill(Path(CGRect(x: origin + CGFloat(col) * pitch, y: mid + CGFloat(row) * pitch, width: cell, height: cell)),
                               with: .color(Color(hex: StudioPixelPalette.waveShade(row: row, steps: height, hue: hue)).opacity(opacity)), style: FillStyle(antialiased: false))
                    }
                }
            }
            if let head = playedColumn, head < cols {
                let x = origin + CGFloat(head) * pitch
                c.fill(Path(CGRect(x: x, y: 0, width: 1, height: size.height)),
                       with: .color(Color(hex: StudioPixelPalette.ramp(hue).tip)), style: FillStyle(antialiased: false))
            }
        }.accessibilityHidden(true)
    }
}
