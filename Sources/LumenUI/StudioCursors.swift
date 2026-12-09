import SwiftUI
import AppKit
import CoreGraphics
import LumenRender

/// AppKit cursors for the timeline surfaces, drawn from the rebuilt Cursor
/// Studio design (Standard skin tokens): the open hand is the design `grab`
/// glyph and the pressed hand is `grabbing`, scaled from the 48-unit
/// viewBox into a 28pt image. Hotspots land on the design's own hotspot
/// fractions so the finger the user sees is the point that drags.
@MainActor enum StudioCursors {
    static let openGrab = make(design: .grab)
    static let closedGrab = make(design: .grabbing)
    static let trim = makeTrim()

    private static func makeTrim() -> NSCursor {
        let image = NSImage(size: NSSize(width: 28, height: 28))
        image.lockFocus()
        let path = NSBezierPath()
        path.move(to: NSPoint(x: 4, y: 14)); path.line(to: NSPoint(x: 24, y: 14))
        path.move(to: NSPoint(x: 9, y: 9)); path.line(to: NSPoint(x: 4, y: 14)); path.line(to: NSPoint(x: 9, y: 19))
        path.move(to: NSPoint(x: 19, y: 9)); path.line(to: NSPoint(x: 24, y: 14)); path.line(to: NSPoint(x: 19, y: 19))
        path.lineCapStyle = .round; path.lineJoinStyle = .round
        NSColor.white.setStroke(); path.lineWidth = 4; path.stroke()
        NSColor.black.setStroke(); path.lineWidth = 1.8; path.stroke()
        image.unlockFocus()
        return NSCursor(image: image, hotSpot: NSPoint(x: 14, y: 14))
    }

    private static func make(design: CursorDesignShape) -> NSCursor {
        let side: CGFloat = 28
        let scale = side / 48
        let image = NSImage(size: NSSize(width: side, height: side))
        image.lockFocus()
        // Draw in top-left (design) coordinates, like the atlas rasterizer:
        // flip y so design y grows downward on screen.
        let transform = NSAffineTransform()
        transform.translateX(by: 0, yBy: side)
        transform.scaleX(by: 1, yBy: -1)
        transform.concat()

        var t = CGAffineTransform(scaleX: scale, y: scale)
        guard let placed = design.path48().copy(using: &t) else {
            image.unlockFocus()
            return .arrow
        }
        let path = NSBezierPath(cgPath: placed)
        let skin = CursorSkin.standard
        NSColor(srgbRed: CGFloat(skin.fillRGB.0), green: CGFloat(skin.fillRGB.1),
                blue: CGFloat(skin.fillRGB.2), alpha: 1).setFill()
        path.fill()
        NSColor(srgbRed: CGFloat(skin.strokeRGB.0), green: CGFloat(skin.strokeRGB.1),
                blue: CGFloat(skin.strokeRGB.2), alpha: 1).setStroke()
        path.lineWidth = CGFloat(skin.strokeWidth48) * scale
        path.lineJoinStyle = .round; path.lineCapStyle = .round
        path.stroke()
        image.unlockFocus()
        // Design hotspot (48-units, y-down) -> image points (y-up).
        let hot = design.hotspot48
        let hotSpot = NSPoint(x: CGFloat(hot.x) * scale, y: side - CGFloat(hot.y) * scale)
        return NSCursor(image: image, hotSpot: hotSpot)
    }
}

private struct StudioGrabRegion: NSViewRepresentable {
    let active: Bool
    let enabled: Bool
    func makeNSView(context: Context) -> StudioGrabView {
        let view = StudioGrabView()
        view.cursor = !enabled ? .arrow : active ? StudioCursors.closedGrab : StudioCursors.openGrab
        return view
    }
    func updateNSView(_ view: StudioGrabView, context: Context) {
        let next = !enabled ? NSCursor.arrow : active ? StudioCursors.closedGrab : StudioCursors.openGrab
        if view.cursor !== next {
            view.cursor = next
            view.window?.invalidateCursorRects(for: view)
            if let window = view.window, view.bounds.contains(view.convert(window.mouseLocationOutsideOfEventStream, from: nil)) { next.set() }
        }
    }
}
@MainActor private final class StudioGrabView: NSView {
    var cursor: NSCursor = .arrow
    override func resetCursorRects() { addCursorRect(bounds, cursor: cursor) }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
extension View {
    func studioGrab(active: Bool, enabled: Bool = true) -> some View {
        overlay { StudioGrabRegion(active: active, enabled: enabled).allowsHitTesting(false) }
    }
}
