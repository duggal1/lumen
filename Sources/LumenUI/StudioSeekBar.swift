import SwiftUI
import LumenCore

/// Whole-program seek surface independent of the zoomed editing viewport.
/// Pointer and clock agree exactly; only decorative emphasis eases.
struct StudioSeekBar: View {
    let model: EditorModel
    @State private var dragging = false
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        let duration = max(model.duration, 0.001)
        let paused = model.playhead
        let playing = model.isPlaying
        GeometryReader { g in
            TimelineView(.animation(paused: !playing)) { _ in
                let time = playing ? model.clock.time(at: HostClock.now()) : paused
                let progress = time.isFinite ? min(max(time / duration, 0), 1) : 0
                StudioPixelTrack(unit: progress, emphasized: dragging || hovering)
            }.id(playing)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .studioGrab(active: dragging)
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { event in
                    if !dragging { dragging = true; model.beginScrub() }
                    model.scrub(to: duration * StudioPixelTrack.fraction(event.location.x, width: g.size.width))
                }
                .onEnded { event in
                    model.scrub(to: duration * StudioPixelTrack.fraction(event.location.x, width: g.size.width))
                    dragging = false
                    model.endScrub()
                })
        }.frame(height: 28)
        .accessibilityRepresentation {
            Slider(value: Binding(get: { model.playhead }, set: { model.seek($0) }), in: 0...duration)
                .accessibilityLabel("Playback position")
        }
        .onDisappear { if dragging { model.endScrub() } }
    }
}
