import SwiftUI
import AppKit

/// The two owner-supplied grab SVG silhouettes, transcribed into native vector
/// paths. Drawing in points preserves the outline at backing scale, without
/// depending on an SVG decoder or introducing a cursor asset dependency.
@MainActor enum StudioCursors {
    static let openGrab = make(closed: false)
    static let closedGrab = make(closed: true)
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

    private static func make(closed: Bool) -> NSCursor {
        let image = NSImage(size: NSSize(width: 28, height: 28))
        image.lockFocus()
        let transform = NSAffineTransform()
        transform.translateX(by: 0, yBy: 28)
        transform.scaleX(by: 1, yBy: -1)
        transform.concat()
        let p = NSBezierPath()
        func m(_ x: CGFloat, _ y: CGFloat) { p.move(to: NSPoint(x: x, y: y)) }
        func l(_ x: CGFloat, _ y: CGFloat) { p.line(to: NSPoint(x: x, y: y)) }
        func q(_ x: CGFloat, _ y: CGFloat, _ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat) {
            p.curve(to: NSPoint(x: x, y: y), controlPoint1: NSPoint(x: a, y: b), controlPoint2: NSPoint(x: c, y: d))
        }
        if closed {
            m(5.25, 13.8); l(5.25, 12.1)
            q(9.6, 10.2, 5.25, 9.6, 7.8, 8.8)
            q(14, 9.5, 10.7, 8, 12.9, 8)
            q(18.4, 9.5, 15.2, 8, 17.2, 8)
            q(22.8, 11.5, 20.3, 8, 22.8, 9.4)
            l(22.8, 16.2); q(5.25, 16.2, 22.8, 27.9, 5.25, 27.9); l(5.25, 13.8)
        } else {
            m(7.6, 13.5); l(7.6, 7.8)
            q(11.8, 7.8, 7.6, 5, 11.8, 5)
            l(11.8, 5.2); q(16, 5.2, 11.8, 2.4, 16, 2.4)
            l(16, 7.1); q(20.2, 7.1, 16, 4.3, 20.2, 4.3)
            l(20.2, 9.7); q(24.4, 9.7, 20.2, 6.9, 24.4, 6.9)
            l(24.4, 17); q(16.3, 25.1, 24.4, 22.2, 21, 25.1)
            l(13.7, 25.1); q(5.7, 20.7, 9.7, 25.1, 7.4, 23.4)
            l(2.9, 16.1); q(6.5, 13.7, 1.5, 13.6, 4.9, 11.6)
            l(7.6, 15.1)
        }
        p.close()
        NSColor(srgbRed: 0.09, green: 0.09, blue: 0.09, alpha: 1).setFill()
        p.fill(); NSColor.white.setStroke(); p.lineWidth = 1.45; p.lineJoinStyle = .round; p.stroke()
        let folds = NSBezierPath()
        let foldXs: [CGFloat] = closed ? [9.6, 14, 18.4] : [11.8, 16, 20.2]
        for x in foldXs {
            folds.move(to: NSPoint(x: x, y: closed ? 10.2 : (x == 11.8 ? 7.8 : x == 16 ? 7.1 : 9.7)))
            folds.line(to: NSPoint(x: x, y: closed ? 13.4 : 13))
        }
        folds.lineWidth = 0.95; folds.lineCapStyle = .round; folds.stroke()
        image.unlockFocus()
        return NSCursor(image: image, hotSpot: NSPoint(x: 14, y: 14))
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
    var cursor = NSCursor.arrow
    override func resetCursorRects() { addCursorRect(bounds, cursor: cursor) }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
extension View {
    func studioGrab(active: Bool, enabled: Bool = true) -> some View {
        overlay { StudioGrabRegion(active: active, enabled: enabled).allowsHitTesting(false) }
    }
}
