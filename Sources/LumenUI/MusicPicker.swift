import SwiftUI
import AVFoundation
import AppKit
import UniformTypeIdentifiers
import LumenAudio
import LumenProject

/// Music is a quiet record bin: pick a mood, tap a sleeve to audition it, tap
/// the cell to put it on the music lane. The previous picker decoded six
/// seconds of every bundled track the moment the page appeared — that was the
/// Studio's other source of lag. Here a sleeve decodes its own short prefix
/// only when it is on screen, and the result is cached in a bounded store.
struct MusicPicker: View {
    let model: EditorModel
    @State private var category = "all"
    @State private var query = ""
    @State private var previewGainDb = -14.0
    @State private var previewTime = 0.0
    @State private var previewDuration = 0.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var playing: String?
    @State private var active: String?
    @State private var player: AVAudioPlayer?
    @State private var progress = 0.0
    @State private var previewError: String?
    @State private var durations: [UUID: Double] = [:]

    private static let moods = ["all", "upbeat", "futuristic", "calm", "epic", "tension"]
    private var tracks: [BundledAudioAssets.Music] { BundledAudioAssets.music }
    private var filtered: [BundledAudioAssets.Music] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return tracks.filter {
            (category == "all" || $0.category == category) &&
            (term.isEmpty || $0.title.localizedCaseInsensitiveContains(term) || $0.category.localizedCaseInsensitiveContains(term))
        }
    }
    private var addedPaths: Set<String> { Set(model.timeline.audio.lanes.compactMap { $0.path }) }
    private var addedTracks: [AudioLane] { model.timeline.audio.lanes.filter { $0.role == .music } }

    private let columns = [GridItem(.flexible(), spacing: 8)]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                Text("Music").font(AppType.label).foregroundStyle(Tok.text)
                Spacer(minLength: 8)
                StudioIconButton(icon: "stop.fill", label: "Stop preview") { stop() }
                    .disabled(active == nil)
                StudioButton(title: "Import…", icon: "plus", kind: .quiet) { importMusic() }
            }
            if !addedTracks.isEmpty { addedSection }
            StudioSliderRow(label: "Preview volume", v: $previewGainDb, range: -48...0,
                            fmt: { "\(Int($0)) dB" }, live: true)
            StudioPicker(sel: $category, options: Self.moods.map { ($0, $0 == "all" ? "All sounds" : $0.capitalized, "music.note") })
                .frame(maxWidth: .infinity)
            HStack(spacing: 8) {
                PixelSymbol("magnifyingglass", size: 13).foregroundStyle(StudioInk.secondary)
                TextField("Find music", text: $query).textFieldStyle(.plain)
                    .font(AppType.body).studioFocus()
                if !query.isEmpty {
                    StudioIconButton(icon: "xmark", label: "Clear search") { query = "" }
                }
            }.padding(.horizontal, 10).frame(height: 34)
                .background(RoundedRectangle(cornerRadius: 10).fill(StudioInk.selected))
            Text("\(filtered.count) \(filtered.count == 1 ? "track" : "tracks")")
                .font(AppType.caption).foregroundStyle(StudioInk.secondary).monospacedDigit()
            if let previewError { Text(previewError).font(AppType.caption).foregroundStyle(Tok.statusBad) }
            if filtered.isEmpty {
                Text(tracks.isEmpty ? "No bundled music. Import an audio file." : "No tracks match this search.")
                    .font(AppType.body).foregroundStyle(StudioInk.secondary)
            }
            LazyVGrid(columns: columns, spacing: 12) {
                ForEach(filtered, id: \.url) { track in
                    Sleeve(track: track,
                           hue: Dieother.mood(track.category),
                           playing: playing == track.url.path,
                           active: active == track.url.path,
                           progress: active == track.url.path ? progress : 0,
                           elapsed: active == track.url.path ? previewTime : 0,
                           duration: active == track.url.path ? previewDuration : 0,
                           onSeek: { seekPreview($0, path: track.url.path) },
                           added: addedPaths.contains(track.url.path),
                           onPreview: { audition(track) },
                           onAdd: { add(track) },
                           onRemove: { remove(track) })
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: category) { _, _ in stop() }
        .onChange(of: query) { _, _ in
            if let active, !filtered.contains(where: { $0.url.path == active }) { stop() }
        }
        .onChange(of: previewGainDb) { _, value in player?.volume = StudioAuditionMath.volume(db: value) }
        .task(id: playing) {
            guard let path = playing else { return }
            while !Task.isCancelled, playing == path, let audio = player {
                guard audio.isPlaying else { stop(); return }
                updateClock(audio)
                do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
            }
        }
        .onDisappear { stop() }
    }

    // MARK: One sleeve — loads only its own comb, only while visible

    private struct Sleeve: View {
        let track: BundledAudioAssets.Music
        let hue: Color
        let playing: Bool
        let active: Bool
        let progress: Double
        let elapsed: Double
        let duration: Double
        let onSeek: (Double) -> Void
        let added: Bool
        let onPreview: () -> Void
        let onAdd: () -> Void
        let onRemove: () -> Void
        @State private var prefix: [Float] = []
        @State private var full: [Float] = []
        @State private var waveformFailed = false

        var body: some View {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(track.title).font(AppType.label).foregroundStyle(StudioInk.text).lineLimit(2)
                        Text(track.category.capitalized).font(AppType.caption).foregroundStyle(StudioInk.secondary)
                    }
                    Spacer(minLength: 0)
                    if added { PixelSymbol("checkmark", size: 12).foregroundStyle(StudioInk.bright) }
                }
                WaveformPeaks(peaks: active && !full.isEmpty ? full : prefix, tint: StudioInk.bright,
                              played: active && !full.isEmpty ? progress : nil, hue: 5)
                    .frame(height: 42)
                    .overlay {
                        if active && !full.isEmpty {
                            GeometryReader { g in
                                Color.clear.contentShape(Rectangle())
                                    .gesture(DragGesture(minimumDistance: 0).onChanged { event in
                                        guard g.size.width > 0 else { return }
                                        onSeek(min(max(Double(event.location.x / g.size.width), 0), 1))
                                    })
                            }
                        }
                    }
                if active {
                    HStack {
                        Text(Self.clock(elapsed))
                        Spacer(minLength: 0)
                        Text(Self.clock(duration))
                    }.font(AppType.mono).monospacedDigit().foregroundStyle(StudioInk.secondary)
                    .accessibilityLabel("Preview \(Self.clock(elapsed)) of \(Self.clock(duration))")
                }
                if active && full.isEmpty {
                    Text(waveformFailed ? "Waveform unavailable" : "Loading waveform…")
                        .font(AppType.caption).foregroundStyle(StudioInk.secondary)
                }
                HStack(spacing: 8) {
                    StudioButton(title: playing ? "Pause" : "Play", icon: playing ? "pause.fill" : "play.fill", kind: .quiet, action: onPreview)
                    Spacer(minLength: 0)
                    StudioButton(title: added ? "Remove" : "Add", icon: added ? "minus" : "plus",
                                 kind: .secondary, action: added ? onRemove : onAdd)
                }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 10).fill(active ? StudioInk.selected : StudioInk.well))
            .accessibilityElement(children: .contain)
            .accessibilityLabel(track.title)
            .task(id: track.url.path) { prefix = await WaveformStore.shared.peaks(for: track.url) }
            .task(id: active) {
                guard active, full.isEmpty else { return }
                waveformFailed = false
                let url = track.url
                do {
                    let version = try await Task.detached(priority: .utility) { try WaveformSourceVersion.inspect(url) }.value
                    let waveform = try await MusicWaveformCache.shared.waveform(for: version)
                    guard !Task.isCancelled else { return }
                    let count = 100
                    full = (0..<count).map { i in
                        waveform.peak(from: waveform.duration * Double(i) / Double(count),
                                      to: waveform.duration * Double(i + 1) / Double(count))
                    }
                } catch {
                    guard !Task.isCancelled else { return }
                    waveformFailed = true
                }
            }
        }
        private static func clock(_ seconds: Double) -> String {
            let total = Int(max(0, seconds.isFinite ? min(seconds, 86_400) : 0))
            return String(format: "%d:%02d", total / 60, total % 60)
        }
    }

    // MARK: Tracks on the music lane

    private var addedSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("On the timeline").font(AppType.caption).foregroundStyle(Tok.text2)
            ForEach(addedTracks) { lane in addedRow(lane) }
        }
        .padding(.top, 4)
    }

    private func addedRow(_ lane: AudioLane) -> some View {
        let duration = max(durations[lane.id] ?? model.timeline.compositionDuration, 0.02)
        let name = lane.path.map { Self.displayName($0) } ?? "Music"
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                PixelBitmap(rows: Bitmap.disc, cell: 1, color: MusicInk.lane).frame(width: 8, height: 8)
                Text(name).font(AppType.label).foregroundStyle(Tok.text).lineLimit(1)
                Spacer(minLength: 8)
                StudioIconButton(icon: "trash", label: "Remove \(name)") { model.removeMusicLane(lane.id) }
            }
            StudioSliderRow(label: "Start", v: laneValue(lane.id, \.placement),
                      range: 0...max(model.timeline.compositionDuration, 0.01),
                      fmt: { String(format: "%.1f s", $0) })
            StudioSliderRow(label: "Volume", v: laneValue(lane.id, \.gainDb), range: -60...0,
                      fmt: { "\(Int($0)) dB" })
            StudioSliderRow(label: "Trim start", v: optionalLaneValue(lane.id, \.trimStart, default: 0),
                      range: 0...(duration - 0.01), fmt: { String(format: "%.1f s", $0) })
            StudioSliderRow(label: "Length", v: optionalLaneValue(lane.id, \.trimDuration,
                      default: max(duration - (lane.trimStart ?? 0), 0.01)),
                      range: 0.01...duration, fmt: { String(format: "%.1f s", $0) })
        }
        .padding(.vertical, 6)
        .task(id: lane.path) {
            guard let path = lane.path,
                  let value = try? await AVURLAsset(url: URL(fileURLWithPath: path)).load(.duration),
                  value.seconds.isFinite, value.seconds > 0 else { return }
            durations[lane.id] = value.seconds
        }
    }

    // MARK: Audio

    private func audition(_ track: BundledAudioAssets.Music) {
        previewError = nil
        if active == track.url.path, let audio = player {
            if playing != nil {
                audio.pause()
                updateClock(audio)
                playing = nil
            } else if audio.play() { playing = track.url.path }
            else { stop(); previewError = "Could not resume preview." }
            return
        }
        stop()
        do {
            let audio = try AVAudioPlayer(contentsOf: track.url)
            audio.volume = StudioAuditionMath.volume(db: previewGainDb)
            guard audio.play() else { previewError = "Could not play this track."; return }
            player = audio
            active = track.url.path
            playing = track.url.path
            updateClock(audio)
        } catch { previewError = "Could not open this audio track." }
    }

    private func updateClock(_ audio: AVAudioPlayer) {
        previewTime = audio.currentTime
        previewDuration = audio.duration
        progress = StudioAuditionMath.fraction(time: previewTime, duration: previewDuration)
    }

    private func seekPreview(_ fraction: Double, path: String) {
        guard active == path, let audio = player, fraction.isFinite else { return }
        audio.currentTime = min(max(fraction, 0), 1) * max(audio.duration - 0.001, 0)
        updateClock(audio)
    }

    private func stop() {
        player?.stop(); player = nil; playing = nil; active = nil
        progress = 0; previewTime = 0; previewDuration = 0
    }

    private func add(_ track: BundledAudioAssets.Music) {
        guard !addedPaths.contains(track.url.path) else { return }
        let start = model.playhead
        model.edit { $0.audio.lanes.append(AudioLane(role: .music, path: track.url.path, placement: start, gainDb: -18)) }
        stop()
    }

    private func remove(_ track: BundledAudioAssets.Music) {
        guard let id = model.timeline.audio.lanes.first(where: { $0.path == track.url.path })?.id else { return }
        model.removeMusicLane(id)
    }

    private func importMusic() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            model.edit { $0.audio.lanes.append(AudioLane(role: .music, path: url.path, placement: model.playhead, gainDb: -18)) }
        }
    }

    /// Peak-pool a sample into fixed buckets so a sleeve shows the real
    /// amplitude envelope of the track, normalized to its own peak.
    nonisolated static func combed(_ pcm: [Float], buckets: Int) -> [Float] {
        guard !pcm.isEmpty else { return [] }
        let peak = pcm.reduce(Float(0)) { max($0, abs($1)) }
        guard peak > 0.0001 else { return [] }
        let n = pcm.count
        var out = [Float](repeating: 0, count: buckets)
        for b in 0..<buckets {
            let lo = b * n / buckets, hi = max(lo + 1, (b + 1) * n / buckets)
            var m: Float = 0
            for i in lo..<min(hi, n) { m = max(m, abs(pcm[i])) }
            out[b] = m / peak
        }
        return out
    }

    static func displayName(_ path: String) -> String {
        if let track = BundledAudioAssets.music.first(where: { $0.url.path == path }) { return track.title }
        let stem = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        return stem.isEmpty ? "Music" : stem
    }

    // MARK: Bindings for lane sliders

    private func laneValue(_ id: UUID, _ key: WritableKeyPath<AudioLane, Double>) -> Binding<Double> {
        Binding(get: { model.timeline.audio.lanes.first(where: { $0.id == id })?[keyPath: key] ?? 0 },
                set: { value in model.edit(coalesce: true) { timeline in
                    guard let index = timeline.audio.lanes.firstIndex(where: { $0.id == id }) else { return }
                    timeline.audio.lanes[index][keyPath: key] = value
                } })
    }

    private func optionalLaneValue(_ id: UUID, _ key: WritableKeyPath<AudioLane, Double?>,
                                   default fallback: Double) -> Binding<Double> {
        Binding(get: { model.timeline.audio.lanes.first(where: { $0.id == id })?[keyPath: key] ?? fallback },
                set: { value in model.edit(coalesce: true) { timeline in
                    guard let index = timeline.audio.lanes.firstIndex(where: { $0.id == id }) else { return }
                    timeline.audio.lanes[index][keyPath: key] = value
                } })
    }
}

/// A bounded, off-main cache of short waveform prefixes. Only a sleeve that is
/// actually on screen asks for an entry, and at most eight stay resident.
private actor WaveformStore {
    static let shared = WaveformStore()
    private var cache: [String: [Float]] = [:]
    private var order: [String] = []
    private let limit = 8

    func peaks(for url: URL) async -> [Float] {
        let key = url.path
        if let hit = cache[key] { return hit }
        let value = await Task.detached(priority: .utility) {
            guard let pcm = try? AudioIO.readMonoPrefix(url, seconds: 1.5), !pcm.isEmpty else { return [] as [Float] }
            return MusicPicker.combed(pcm, buckets: 24)
        }.value
        guard !value.isEmpty else { return [] }
        cache[key] = value
        order.removeAll { $0 == key }
        order.append(key)
        while order.count > limit {
            let oldest = order.removeFirst()
            cache[oldest] = nil
        }
        return value
    }
}
