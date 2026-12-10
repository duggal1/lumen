import Foundation
import LumenProject

/// Conservative routing: only a provably static visual composition can share
/// a rendered sample. All other timelines retain the exact full-render route.
enum ExportRenderRoute: Equatable {
    case fullRender, heldFrameReuse

    static func select(_ tl: Timeline) -> Self {
        guard let d = tl.derived,
              tl.style.background == .solid,
              tl.clips.isEmpty, tl.webcam == nil, tl.layouts.isEmpty,
              tl.zoom.isEmpty, !tl.captions.enabled, !tl.shortcutOverlay.enabled,
              tl.overlays.masks.isEmpty, tl.overlays.highlights.isEmpty,
              tl.overlays.loupes.isEmpty, tl.overlays.taps.isEmpty, tl.overlays.texts.isEmpty,
              d.autoMasks.isEmpty, d.clicks.isEmpty,
              d.crop.keys.isEmpty, d.viewportCrop.rects.isEmpty,
              !d.cursor.opacity.isEmpty, d.cursor.opacity.allSatisfy({ $0 == 0 }),
              d.camera.lz.allSatisfy({ $0 == 0 }),
              d.camera.yaw.allSatisfy({ $0 == 0 }), d.camera.pitch.allSatisfy({ $0 == 0 }),
              d.layout.samples.dropFirst().allSatisfy({ $0 == d.layout.samples.first }) else { return .fullRender }
        return .heldFrameReuse
    }
}

public struct GIFExportOptions: Sendable {
    public let width: Int
    public let fps: Int
    public let loop: Bool
    /// Global palette colours for the two-pass GIF build (2...256).
    /// 256 is the GIF format maximum and the default; fewer colours trade
    /// quality for smaller files only when the caller explicitly asks.
    public let paletteColors: Int
    public init(width: Int = 800, fps: Int = 15, loop: Bool = true, paletteColors: Int = 256) {
        self.width = min(max(width, 160), 1600) & ~1
        self.fps = min(max(fps, 5), 30)
        self.loop = loop
        self.paletteColors = min(max(paletteColors, 2), 256)
    }
    public func dimensions(aspect: Double) -> (Int, Int) {
        let a = aspect.isFinite && aspect > 0 ? min(max(aspect, 0.1), 10) : 16.0 / 9
        let w = min(width, Int(1600 * a)) & ~1
        let h = max(2, Int((Double(w) / a).rounded())) & ~1
        return (max(w, 2), h)
    }
}
