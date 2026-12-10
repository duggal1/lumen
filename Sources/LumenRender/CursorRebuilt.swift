import Foundation
import CoreGraphics
import LumenCore
import LumenProject

// MARK: - Design extraction (custom-cursor.html, "Cursor Studio", §11)
//
// The HTML page's `packs` object ships 8 collections × 4 states, every glyph
// on a 48×48 viewBox. Tokens extracted verbatim (fill / stroke / width @48):
//
//   Standard     #fff / #000       2.2  round caps+joins   (geometry shipped)
//   Sketch-based #fff / #191919    2.05 + dashed echo #333 0.65 @.58 + hatch #777 .6 @.55
//   Pixelated    #fff / #171717    2.0  crispEdges, miter joins (miterlimit 2)
//   Novel        #fff / #171717    2.1  round, own arrow geometry, hatch #777 1.1
//   Bubblegum    #ffc6e5 / #7d2c59 2.5  round, highlight #fff4fa 1.65   (shipped)
//   Ink          #171717 / #fff    2.5  round              (shipped, dark-fill pair)
//   Chrome       metal gradient (#fff → #d6e0ec @.38 → #8191a7 @.52 →
//                #f7fbff @.68 → #a1b0c3) / #222d3d 1.9, white highlight 1.1 @.9
//   Porcelain    #f7fbff / #4d647e 1.55, highlight #b5c7d7 1.1
//
// States in every pack: arrow, pointer, grab, grabbing.
// HTML hotspots (48-units, Standard family): arrow (12,6), pointer (13,4),
// grab (24,4), grabbing (25,6). Novel differs; shipped skins use Standard's.
// The HTML defines no drop shadow; separation comes from the old atlas shadow
// token (offset (0,-10), blur 18, black @.35, in point units — see CursorAtlas).
// Preview size in the page is a 16...144px slider (default 88); Lumen sizes
// come from CursorStyle.size (0.5...2.0× of the 32pt atlas box).
//
// Shipped set (deliberately ×3, §11.2/§12 budget): the Standard geometry
// family in three colourways spanning light-fill / dark-fill / colour —
// Standard, Ink, Bubblegum. Sketch/Pixelated/Novel/Chrome/Porcelain are
// extracted above but not shipped; adding one later is a new CursorSkin case
// plus its tokens, with no renderer change.
//
// Vector-atlas decision (§11.3, crisp at 3–4× zoom): glyphs stay vector
// (CGPath parsed from the extracted path data) and are rasterised once per
// skin/shape/ink into the mip-mapped atlas at 256px per 32pt box (8×).
// Renderer displays S = 32·backing·size·pxPerSrc·zoom^(1−compensation)·press
// canvas pixels. Worst case at default size 1, compensation 0.5, backing 2:
// 4× zoom over a 3840 canvas from a 1920 source (pxPerSrc 2) gives S = 256px
// — exactly atlas resolution (1:1, anti-aliasing intact); a 1080p canvas
// gives 128px (2× supersampled). Only size >1 at 4× exceeds the source, and
// then the mip chain filters smoothly — soft, never blocky. (Raising the
// atlas to 512px is a memory/quality trade for the orchestrator to call.)

/// One shipped cursor colourway from the Cursor Studio design.
public enum CursorSkin: String, Codable, CaseIterable, Sendable {
    case standard, ink, bubblegum

    public var studioTitle: String {
        switch self {
        case .standard: "Standard"
        case .ink: "Ink"
        case .bubblegum: "Bubblegum"
        }
    }

    /// Fill colour (sRGB 0...1). A non-nil user ink overrides this only.
    public var fillRGB: (Double, Double, Double) {
        switch self {
        case .standard: (1, 1, 1)                                        // #fff
        case .ink: (0x17 / 255, 0x17 / 255, 0x17 / 255)                  // #171717
        case .bubblegum: (1, 0xC6 / 255, 0xE5 / 255)                     // #ffc6e5
        }
    }

    /// Stroke colour (sRGB 0...1).
    public var strokeRGB: (Double, Double, Double) {
        switch self {
        case .standard: (0, 0, 0)                                        // #000
        case .ink: (1, 1, 1)                                             // #fff
        case .bubblegum: (0x7D / 255, 0x2C / 255, 0x59 / 255)            // #7d2c59
        }
    }

    /// Design stroke width in 48-unit viewBox units (Standard 2.2, Ink and
    /// Bubblegum 2.5). Atlas code scales it by the glyph scale factor.
    public var strokeWidth48: Double {
        switch self {
        case .standard: 2.2
        case .ink, .bubblegum: 2.5
        }
    }

    /// Highlight stroke colour/width for Bubblegum (#fff4fa @ 1.65); nil for
    /// the single-stroke skins.
    public var highlightRGB: (Double, Double, Double)? {
        switch self {
        case .bubblegum: (1, 0xF4 / 255, 0xFA / 255)
        case .standard, .ink: nil
        }
    }

    public var highlightWidth48: Double { 1.65 }

    /// Pre-collapse CursorPack that renders this skin (compatibility shim
    /// until the orchestrator collapses CursorPack itself — see report).
    public var legacyPack: CursorPack {
        switch self {
        case .standard: .system
        case .ink: .mono
        case .bubblegum: .pink
        }
    }

    public init(pack: CursorPack) { self = pack.rebuiltSkin }
}

extension CursorPack {
    /// The rebuilt skin a legacy pack renders as. This is the migration
    /// table for projects saved under the old 43-case enum: dark packs keep
    /// a dark fill (Ink), colour packs become the colourway (Bubblegum),
    /// everything else becomes Standard. Exhaustive on purpose — adding a
    /// legacy case without a skin decision must not compile quietly.
    public var rebuiltSkin: CursorSkin {
        switch self {
        case .mono, .skeleton, .space, .monster, .lava, .choco, .astro, .robot, .mech, .neon:
            .ink
        case .lavender, .coral, .sky, .mint, .lemon, .pink, .wood, .grass, .ember,
             .plush, .fuzzy, .jelly, .pastel, .water, .cactus, .leaf, .cookie,
             .glove, .knit, .lowpoly:
            .bubblegum
        case .system, .minimal, .dot, .pro, .holiday, .chrome, .pixel, .outline,
             .holo, .marble, .terrazzo, .glass, .cloud:
            .standard
        }
    }

    /// Every rebuilt skin draws its own artwork per recorded shape — the old
    /// one-glyph stylized packs (dot/holiday/pixel/outline) are deleted.
    public var preservesShape: Bool { true }
}

/// The four states the design defines, with path data transcribed verbatim
/// from the Standard pack (the shipped skins share this geometry) and the
/// design's own hotspots.
public enum CursorDesignShape: String, CaseIterable, Sendable {
    case arrow, pointer, grab, grabbing

    /// SVG path data in 48-unit viewBox space, tracked from custom-cursor.html.
    public var pathD: String {
        switch self {
        case .arrow:
            "M11 6.9C11 5.4 12.4 5 13.6 6L38.2 26.8C39.8 28.2 39.1 29.6 37.2 29.9L25.5 31.7Q24.5 31.9 23.8 32.6L14.2 41.2C12.7 42.5 11 42 11 40.1Z"
        case .pointer:
            "M16 43V40.9C16 39 15 37.9 13.6 36.6C10.7 34 8.8 30.3 6.2 27C4.6 25 4.8 22.8 6.7 21.5C9.1 19.8 11.8 22.1 14 25L9.8 8.6C9.1 5.5 10.3 3.5 12.6 3.5C15.1 3.5 16.4 6.3 17 9.1L20 20.1V17.4C20 14.9 21.5 13.6 23.8 13.6C26.4 13.6 27.3 15.5 27.6 18.4L27.9 20.1C28 16.5 29.6 14.2 32.2 14.2C35.2 14.2 36.2 16.6 36.3 20.2C36.7 17.8 38.2 16.8 40.2 17C42.7 17.3 43.2 19.4 43 22.5L42.5 29.2C42.2 33.2 40.4 35.5 38.3 38C37 39.5 37 41 37.2 43H34.3C32.2 43 31.2 39.7 29.7 39.7C28.1 39.7 27.3 43 25.1 43Z"
        case .grab:
            "M16 43V40.9C16 39 15 37.9 13.5 36.5C10.8 34 8.7 30.3 6.2 27C4.6 25 4.8 22.8 6.7 21.5C9.1 19.8 11.8 22 14 24.8L9.3 12.4C8.1 9.3 9.1 7 11.5 6.5C14 6 15.9 8.5 17.4 12L20 18.9V8.4C20 5.3 21.7 3.8 24.2 3.8C27 3.8 28.2 5.5 28.2 8.5V19L29 10.5C29.4 7.6 31.2 6.2 33.5 6.5C36 6.8 37 8.9 36.6 12L35.9 20L39 13.9C40.2 11.5 42.2 11.1 43.9 12.4C45.5 13.6 44.8 16 44.2 18.3L41.9 29.4C41.1 33.3 39.9 35.5 38.2 38C36.9 39.8 37 41.2 37.2 43H34.3C32.2 43 31.2 39.7 29.7 39.7C28.1 39.7 27.3 43 25.1 43Z"
        case .grabbing:
            "M16 41V38.7C16 37 14.7 35.8 13.3 34.4C10.5 31.7 7.1 28.2 6.1 24.1C5.3 21 6.6 18.7 9 18C11.3 17.3 13.3 18.9 14.9 21L12.2 13.7C11.2 10.9 12.5 8.4 15 7.9C17.8 7.3 19.3 9 20.1 12.3L20.5 13.5V10.1C20.5 7.1 22 5.5 24.7 5.5C27.5 5.5 29 7.3 29 10.2V13.4L29.5 10.4C30 7.4 31.6 6.2 34.1 6.5C37 6.8 38.2 8.7 38.2 11.8V13.7C39 10.7 40.8 9.5 42.9 10.2C45 10.9 45.1 13.1 45 15.5L44.5 23.4C44.2 28.1 42.1 31.1 39.6 34.3C37.7 36.8 37.7 38.6 38 41H34.5C32.2 41 31.4 37.7 29.7 37.7C28 37.7 27.2 41 24.9 41Z"
        }
    }

    /// Bubblegum-only highlight sub-paths, verbatim from the design.
    public var highlightD: String {
        switch self {
        case .arrow: "M14 10 24 18"
        case .pointer: "M12.8 8 14.5 14.5"
        case .grab: "M23 8V13"
        case .grabbing: "M24 9Q25 8 26 10"
        }
    }

    /// Hotspot in 48-unit viewBox space (the design's `hotspots` table).
    public var hotspot48: CGPoint {
        switch self {
        case .arrow: CGPoint(x: 12, y: 6)
        case .pointer: CGPoint(x: 13, y: 4)
        case .grab: CGPoint(x: 24, y: 4)
        case .grabbing: CGPoint(x: 25, y: 6)
        }
    }

    /// Uniform atlas scale: 48-unit art into the 32pt box.
    public var scale: CGFloat { 0.60 }

    /// Where the hotspot lands in the 32pt atlas box (points, top-left).
    /// Glyphs are placed by this anchor, so the stored hotspot is exact by
    /// construction at any atlas resolution.
    public var anchorPt: CGPoint {
        switch self {
        case .arrow: CGPoint(x: 4.5, y: 3.0)
        case .pointer: CGPoint(x: 10, y: 3.0)
        case .grab: CGPoint(x: 16, y: 3.0)
        case .grabbing: CGPoint(x: 16, y: 4.0)
        }
    }

    /// CGPath in raw 48-unit design space (for AppKit previews/cursors that
    /// place the glyph themselves).
    public func path48() -> CGPath { SVGPath.parse(pathD) }

    /// CGPath in atlas placement space (already scaled + anchored).
    /// Defined here because SVGPath lives in CursorAtlas.swift (same module).
    public func placedPath() -> CGPath {
        let raw = SVGPath.parse(pathD)
        let hot = hotspot48, s = scale, a = anchorPt
        var t = CGAffineTransform(translationX: a.x - hot.x * s, y: a.y - hot.y * s)
            .scaledBy(x: s, y: s)
        return raw.copy(using: &t) ?? raw
    }

    public func placedHighlightPath() -> CGPath {
        let raw = SVGPath.parse(highlightD)
        let hot = hotspot48, s = scale, a = anchorPt
        var t = CGAffineTransform(translationX: a.x - hot.x * s, y: a.y - hot.y * s)
            .scaledBy(x: s, y: s)
        return raw.copy(using: &t) ?? raw
    }

    /// The design shape a recorded stock shape renders as, or nil when the
    /// stock shape is procedural (iBeam, crosshair, resizes, notAllowed,
    /// contextMenu — the design defines no glyph for those, so CursorAtlas
    /// draws them in the skin's own tokens instead of borrowing the arrow).
    public init?(stock: StockCursor) {
        switch stock {
        case .arrow: self = .arrow
        case .pointingHand: self = .pointer
        case .openHand: self = .grab
        case .closedHand: self = .grabbing
        case .iBeam, .crosshair, .resizeLeftRight, .resizeUpDown, .notAllowed, .contextMenu:
            return nil
        }
    }
}

// MARK: - Click impulse (zero-float law, §3.7/§5.2)
//
// The click response is a *scale* impulse around the hotspot, never a
// position offset: the renderer anchors the sprite at
// `origin = centre − hotspot·S·press`, so the hotspot's screen position is
// the pointer exactly for every press value. The impulse is an analytic
// critically-damped spring (ω = 50; the Director's ω = 38 press spring
// needs 367 ms to fall below the snap epsilon from a 0.86 press — verified
// by the Track 4 Python sim — so 50 is the rate that settles inside the
// §5.2 window) with
// snap-to-rest: once |value−target| and |velocity| are within epsilon the
// value is *exactly* the target and velocity exactly 0, so a released click
// decays to scale 1.0 inside the ≤300ms window and stays bit-exact forever.
// There is no time-based term anywhere: at rest (value == target, v == 0)
// every step returns the same value, which is the zero-float guarantee for
// the scale channel. Recordly's sway/idle oscillator is deliberately absent.

public struct CursorClickImpulse: Sendable, Equatable {
    public var value: Double = 1.0
    public var velocity: Double = 0.0
    public var omega: Double = 50
    public var snapEpsilon: Double = 1e-4

    public init() {}

    /// Advance one frame. `down` targets the user's press scale; release
    /// targets exactly 1. Hostile dt/target (NaN, ∞, ≤0) is a no-op — the
    /// impulse can never poison the render with a non-finite scale.
    public mutating func step(down: Bool, pressScale: Double, dt: Double) {
        guard dt.isFinite, dt > 0, pressScale.isFinite, omega.isFinite, omega > 0 else { return }
        let target = down ? min(max(pressScale, 0.5), 1.0) : 1.0
        springStep(&value, &velocity, target: target, omega: omega, dt: dt)
        snap(to: target)
    }

    public mutating func snap(to target: Double) {
        guard target.isFinite, abs(value - target) <= snapEpsilon, abs(velocity) <= snapEpsilon else { return }
        value = target
        velocity = 0
    }

    /// Closed-form scale `elapsed` after a release from `scale0` at rest, and
    /// its velocity. Returns exactly 1.0 once settled (≤300ms for any
    /// pressScale ≥ 0.5 at ω=50) or past the settle window. Pure; used by
    /// tests and by any caller that wants the impulse without state.
    public static func scaleAfterRelease(elapsed: Double, from scale0: Double,
                                         omega: Double = 50, snapEpsilon: Double = 1e-4) -> Double {
        guard elapsed.isFinite, scale0.isFinite, omega.isFinite, omega > 0 else { return 1.0 }
        if elapsed <= 0 { return min(max(scale0, 0.5), 1.0) }
        let d0 = scale0 - 1.0
        let e = exp(-omega * elapsed)
        let x = 1.0 + (d0 + omega * d0 * elapsed) * e
        let v = (0 - omega * (omega * d0) * elapsed) * e
        if elapsed >= 0.3 || (abs(x - 1.0) <= snapEpsilon && abs(v) <= snapEpsilon) { return 1.0 }
        return x
    }
}
