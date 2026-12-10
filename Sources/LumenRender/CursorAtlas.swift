import Foundation
import Metal
import CoreGraphics
import AppKit
import simd
import LumenCore
import LumenProject

public struct CustomCursor: Sendable {
    public var id: UInt16; public var png: Data; public var hot: SIMD2<Double>
    /// Capture-time AppKit logical dimensions; PNG pixels alone lose Retina scale.
    public var logicalSize: SIMD2<Double>? = nil
}

public enum CursorLibrary {
    private struct Row: Codable {
        var id: UInt16; var png: Data; var hotX: Double; var hotY: Double
        var logicalWidth: Double?; var logicalHeight: Double?
    }
    public static func load(from url: URL) -> [CustomCursor] {
        guard let d = try? Data(contentsOf: url), let rows = try? JSONDecoder().decode([Row].self, from: d) else { return [] }
        return rows.map { row in
            let size: SIMD2<Double>? = if let w = row.logicalWidth, let h = row.logicalHeight,
                                            w.isFinite, h.isFinite, w > 0, h > 0 { SIMD2(w, h) } else { nil }
            return CustomCursor(id: row.id, png: row.png, hot: [row.hotX, row.hotY], logicalSize: size)
        }
    }
}

/// Minimal SVG path parser (M L H V C S Q A Z, absolute + relative) -> CGPath, in the SVG's own units.
enum SVGPath {
    static func parse(_ d: String) -> CGPath {
        let s = Array(d.utf8)
        var i = 0
        let out = CGMutablePath()
        var cur = CGPoint.zero, start = CGPoint.zero
        var lastC: CGPoint?, lastQ: CGPoint?
        var cmd: UInt8 = 0
        func isSep(_ c: UInt8) -> Bool { c == 32 || c == 44 || c == 10 || c == 9 || c == 13 }
        func isDigit(_ c: UInt8) -> Bool { c >= 48 && c <= 57 }
        func skip() { while i < s.count && isSep(s[i]) { i += 1 } }
        func num() -> CGFloat? {
            skip()
            guard i < s.count else { return nil }
            var j = i
            if s[j] == 45 || s[j] == 43 { j += 1 }
            var dot = false, digits = false
            while j < s.count {
                if isDigit(s[j]) { digits = true; j += 1 }
                else if s[j] == 46 && !dot { dot = true; j += 1 }
                else { break }
            }
            guard digits else { return nil }
            if j < s.count, s[j] == 101 || s[j] == 69 {
                var k = j + 1
                if k < s.count, s[k] == 45 || s[k] == 43 { k += 1 }
                if k < s.count, isDigit(s[k]) { while k < s.count && isDigit(s[k]) { k += 1 }; j = k }
            }
            let v = Double(String(decoding: s[i..<j], as: UTF8.self)) ?? 0
            i = j
            return CGFloat(v)
        }
        func flag() -> Bool? {
            skip()
            guard i < s.count, s[i] == 48 || s[i] == 49 else { return nil }
            let v = s[i] == 49
            i += 1
            return v
        }
        while true {
            skip()
            guard i < s.count else { break }
            let ch = s[i]
            if (ch >= 65 && ch <= 90) || (ch >= 97 && ch <= 122) { cmd = ch; i += 1 } else if cmd == 0 { break }
            let rel = cmd >= 97
            let up = rel ? cmd - 32 : cmd
            func P(_ x: CGFloat, _ y: CGFloat) -> CGPoint { rel ? CGPoint(x: cur.x + x, y: cur.y + y) : CGPoint(x: x, y: y) }
            let keepC = up == UInt8(ascii: "C") || up == UInt8(ascii: "S")
            let keepQ = up == UInt8(ascii: "Q")
            switch up {
            case UInt8(ascii: "M"):
                guard let x = num(), let y = num() else { return out }
                let p = P(x, y); out.move(to: p); cur = p; start = p
                cmd = rel ? UInt8(ascii: "l") : UInt8(ascii: "L")
            case UInt8(ascii: "L"):
                guard let x = num(), let y = num() else { return out }
                let p = P(x, y); out.addLine(to: p); cur = p
            case UInt8(ascii: "H"):
                guard let x = num() else { return out }
                let p = CGPoint(x: rel ? cur.x + x : x, y: cur.y); out.addLine(to: p); cur = p
            case UInt8(ascii: "V"):
                guard let y = num() else { return out }
                let p = CGPoint(x: cur.x, y: rel ? cur.y + y : y); out.addLine(to: p); cur = p
            case UInt8(ascii: "C"):
                guard let a = num(), let b = num(), let c2 = num(), let d2 = num(), let x = num(), let y = num() else { return out }
                let c1 = P(a, b), c2p = P(c2, d2), p = P(x, y)
                out.addCurve(to: p, control1: c1, control2: c2p); lastC = c2p; cur = p
            case UInt8(ascii: "S"):
                guard let c2 = num(), let d2 = num(), let x = num(), let y = num() else { return out }
                let c1 = lastC.map { CGPoint(x: 2 * cur.x - $0.x, y: 2 * cur.y - $0.y) } ?? cur
                let c2p = P(c2, d2), p = P(x, y)
                out.addCurve(to: p, control1: c1, control2: c2p); lastC = c2p; cur = p
            case UInt8(ascii: "Q"):
                guard let a = num(), let b = num(), let x = num(), let y = num() else { return out }
                let c = P(a, b), p = P(x, y)
                out.addQuadCurve(to: p, control: c); lastQ = c; cur = p
            case UInt8(ascii: "A"):
                guard let rx = num(), let ry = num(), let rot = num(), let large = flag(), let sweep = flag(), let x = num(), let y = num() else { return out }
                let p = P(x, y)
                arc(out, from: cur, rx: rx, ry: ry, rot: rot, large: large, sweep: sweep, to: p); cur = p
            case UInt8(ascii: "Z"):
                out.closeSubpath(); cur = start; cmd = 0
            default:
                return out
            }
            if !keepC { lastC = nil }
            if !keepQ { lastQ = nil }
        }
        _ = lastQ
        return out
    }

    private static func arc(_ path: CGMutablePath, from p0: CGPoint, rx rx0: CGFloat, ry ry0: CGFloat, rot: CGFloat,
                            large: Bool, sweep: Bool, to p1: CGPoint) {
        if p0 == p1 { return }
        var rx = abs(rx0), ry = abs(ry0)
        if rx == 0 || ry == 0 { path.addLine(to: p1); return }
        let phi = rot * .pi / 180, cp = cos(phi), sp = sin(phi)
        let dx = (p0.x - p1.x) / 2, dy = (p0.y - p1.y) / 2
        let x1 = cp * dx + sp * dy, y1 = -sp * dx + cp * dy
        let lam = (x1 * x1) / (rx * rx) + (y1 * y1) / (ry * ry)
        if lam > 1 { let k = lam.squareRoot(); rx *= k; ry *= k }
        let num = rx * rx * ry * ry - rx * rx * y1 * y1 - ry * ry * x1 * x1
        let den = rx * rx * y1 * y1 + ry * ry * x1 * x1
        guard den > 0 else { path.addLine(to: p1); return }
        let co = (large == sweep ? CGFloat(-1) : CGFloat(1)) * max(0, num / den).squareRoot()
        let cxp = co * rx * y1 / ry, cyp = -co * ry * x1 / rx
        let cx = cp * cxp - sp * cyp + (p0.x + p1.x) / 2
        let cy = sp * cxp + cp * cyp + (p0.y + p1.y) / 2
        let th1 = atan2((y1 - cyp) / ry, (x1 - cxp) / rx)
        let th2 = atan2((-y1 - cyp) / ry, (-x1 - cxp) / rx)
        var dth = th2 - th1
        if !sweep && dth > 0 { dth -= 2 * .pi } else if sweep && dth < 0 { dth += 2 * .pi }
        let n = max(Int(ceil(abs(dth) / (.pi / 2))), 1)
        let d = dth / CGFloat(n), t = 4 / 3 * tan(d / 4)
        func map(_ u: CGFloat, _ v: CGFloat) -> CGPoint { CGPoint(x: cx + rx * cp * u - ry * sp * v, y: cy + rx * sp * u + ry * cp * v) }
        var a = th1
        for _ in 0..<n {
            let b = a + d
            path.addCurve(to: map(cos(b), sin(b)),
                          control1: map(cos(a) - t * sin(a), sin(a) + t * cos(a)),
                          control2: map(cos(b) + t * sin(b), sin(b) - t * cos(b)))
            a = b
        }
    }
}

/// Vector cursor art rasterized at 8× into a mip-mapped texture array. Each
/// layer is a 32 pt box (256 px), top-left origin. Design shapes (arrow,
/// pointer, grab, grabbing) are the Cursor Studio paths placed by their
/// design hotspots; the remaining stock shapes are drawn procedurally in the
/// skin's tokens. Captured custom cursors keep their real artwork.
public final class CursorAtlas {
    public struct Entry { public var layer: Int; public var hot: SIMD2<Double> }   // hot normalized to the layer
    public let texture: MTLTexture
    public let skin: CursorSkin
    public let ink: RGBA?
    private var map: [UInt16: Entry] = [:]
    static let px = 256, pts = 32.0

    /// Cache identity for (skin, ink). The renderer must rebuild when this
    /// changes — keying on pack alone left a stale atlas after an ink edit.
    public static func cacheKey(skin: CursorSkin, ink: RGBA?) -> String {
        guard let ink else { return "\(skin.rawValue)|none" }
        func byte(_ v: Float) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
        return "\(skin.rawValue)|\(byte(ink.r)),\(byte(ink.g)),\(byte(ink.b)),\(byte(ink.a))"
    }

    public init?(device: MTLDevice, queue: MTLCommandQueue, skin: CursorSkin, customs: [CustomCursor], ink: RGBA? = nil) {
        let ids = StockCursor.allCases.map(\.rawValue)
        let d = MTLTextureDescriptor()
        d.textureType = .type2DArray; d.pixelFormat = .rgba8Unorm
        d.width = Self.px; d.height = Self.px; d.arrayLength = ids.count + customs.count
        d.mipmapLevelCount = Int(log2(Double(Self.px))) + 1
        d.usage = [.shaderRead, .renderTarget]
        guard let t = device.makeTexture(descriptor: d) else { return nil }
        texture = t; self.skin = skin; self.ink = ink
        for (i, id) in ids.enumerated() {
            guard let shape = StockCursor(rawValue: id) else { continue }
            let (bytes, hot) = Self.stockRaster(skin: skin, shape: shape, ink: ink)
            t.replace(region: MTLRegionMake2D(0, 0, Self.px, Self.px), mipmapLevel: 0, slice: i, withBytes: bytes,
                      bytesPerRow: Self.px * 4, bytesPerImage: Self.px * Self.px * 4)
            map[id] = Entry(layer: i, hot: hot)
        }
        // Captured system cursors that have no stock equivalent keep their real
        // artwork instead of silently falling back to the rebuilt arrow.
        for (j, custom) in customs.enumerated() {
            guard let (bytes, hot) = Self.customRaster(custom) else { continue }
            let layer = ids.count + j
            t.replace(region: MTLRegionMake2D(0, 0, Self.px, Self.px), mipmapLevel: 0, slice: layer, withBytes: bytes,
                      bytesPerRow: Self.px * 4, bytesPerImage: Self.px * Self.px * 4)
            map[custom.id] = Entry(layer: layer, hot: hot)
        }
        if let cb = queue.makeCommandBuffer(), let b = cb.makeBlitCommandEncoder() {
            b.generateMipmaps(for: t); b.endEncoding(); cb.commit(); cb.waitUntilCompleted()
        }
    }

    /// Compatibility shim for callers still holding a legacy CursorPack
    /// (Renderer, StudioControls) until the pack enum itself collapses.
    public convenience init?(device: MTLDevice, queue: MTLCommandQueue, pack: CursorPack, customs: [CustomCursor], ink: RGBA? = nil) {
        self.init(device: device, queue: queue, skin: pack.rebuiltSkin, customs: customs, ink: ink)
    }

    /// Uses the same rasterizer and arrow artwork as the exported cursor.
    public static func previewImage(skin: CursorSkin, ink: RGBA? = nil) -> NSImage? {
        previewImage(skin: skin, shape: .arrow, ink: ink)
    }

    public static func previewImage(skin: CursorSkin, shape: StockCursor, ink: RGBA? = nil) -> NSImage? {
        let (bytes, _) = stockRaster(skin: skin, shape: shape, ink: ink)
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let cg = CGImage(width: px, height: px, bitsPerComponent: 8, bitsPerPixel: 32,
                               bytesPerRow: px * 4, space: CGColorSpace(name: CGColorSpace.displayP3)!,
                               bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                               provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: pts, height: pts))
    }

    /// Compatibility shim: legacy pack previews render through its rebuilt skin.
    public static func previewImage(pack: CursorPack, ink: RGBA? = nil) -> NSImage? {
        previewImage(skin: pack.rebuiltSkin, ink: ink)
    }

    /// Compatibility shim: legacy per-shape pack previews.
    public static func previewImage(pack: CursorPack, shape: StockCursor) -> NSImage? {
        previewImage(skin: pack.rebuiltSkin, shape: shape)
    }

    /// Rasterizes one captured cursor PNG into the same 32 pt box as the stock
    /// art. The hotspot is remapped through the fit rect so the click point
    /// stays exact even when the bitmap is scaled.
    static func customRaster(_ cursor: CustomCursor) -> ([UInt8], SIMD2<Double>)? {
        guard let image = NSImage(data: cursor.png) else { return nil }
        var rect = CGRect(origin: .zero, size: image.size)
        guard let cg = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return nil }
        let iw = CGFloat(cg.width), ih = CGFloat(cg.height)
        guard iw > 0, ih > 0 else { return nil }
        let s = min(pts / iw, pts / ih)
        let w = iw * s, h = ih * s
        let x0 = (pts - w) / 2, y0 = (pts - h) / 2
        var buf = [UInt8](repeating: 0, count: px * px * 4)
        buf.withUnsafeMutableBytes { p in
            guard let c = CGContext(data: p.baseAddress, width: px, height: px, bitsPerComponent: 8, bytesPerRow: px * 4,
                                    space: CGColorSpace(name: CGColorSpace.displayP3)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            let k = CGFloat(px) / CGFloat(pts)
            c.scaleBy(x: k, y: k)
            c.interpolationQuality = .high
            c.draw(cg, in: CGRect(x: x0, y: y0, width: w, height: h))
        }
        let iwPt = max(cursor.logicalSize?.x ?? Double(image.size.width), 1)
        let ihPt = max(cursor.logicalSize?.y ?? Double(image.size.height), 1)
        let hx = (cursor.hot.x / iwPt * Double(w) + Double(x0)) / pts
        let hy = (cursor.hot.y / ihPt * Double(h) + Double(y0)) / pts
        return (buf, SIMD2(min(max(hx, 0), 1), min(max(hy, 0), 1)))
    }

    public func entry(_ shape: UInt16) -> Entry? { map[shape] ?? map[StockCursor.arrow.rawValue] }

    /// The atlas and preview use the identical top-left row and hotspot contract.
    static func stockRaster(skin: CursorSkin, shape: StockCursor, ink: RGBA? = nil) -> ([UInt8], SIMD2<Double>) {
        var hot = SIMD2<Double>(4.5, 3.0)
        let bytes = raster { hot = art($0, skin, shape, tint: ink) }
        return (bytes, hot / pts)
    }

    /// Compatibility shim for tests/callers still rasterizing by legacy pack.
    static func stockRaster(pack: CursorPack, shape: StockCursor, ink: RGBA? = nil) -> ([UInt8], SIMD2<Double>) {
        stockRaster(skin: pack.rebuiltSkin, shape: shape, ink: ink)
    }

    private static func raster(_ draw: (CGContext) -> Void) -> [UInt8] {
        var buf = [UInt8](repeating: 0, count: px * px * 4)
        buf.withUnsafeMutableBytes { p in
            guard let c = CGContext(data: p.baseAddress, width: px, height: px, bitsPerComponent: 8, bytesPerRow: px * 4,
                                    space: CGColorSpace(name: CGColorSpace.displayP3)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            let k = CGFloat(px) / CGFloat(pts)
            c.translateBy(x: 0, y: CGFloat(px)); c.scaleBy(x: k, y: -k)          // top-left origin, units = points
            c.setLineJoin(.round); c.setLineCap(.round)
            draw(c)
        }
        return buf
    }

    /// Returns the hotspot in points. `tint` (user ink) overrides the fill
    /// only; the stroke always keeps the skin's token so a recoloured cursor
    /// keeps its designed outline.
    private static func art(_ c: CGContext, _ skin: CursorSkin, _ s: StockCursor, tint: RGBA? = nil) -> SIMD2<Double> {
        func channel(_ value: Float?, _ fallback: Double) -> CGFloat {
            guard let value, value.isFinite else { return CGFloat(fallback) }
            return CGFloat(min(max(value, 0), 1))
        }
        func color(_ rgb: (Double, Double, Double)) -> CGColor {
            CGColor(srgbRed: CGFloat(rgb.0), green: CGFloat(rgb.1), blue: CGFloat(rgb.2), alpha: 1)
        }
        let fill = tint.map { CGColor(srgbRed: channel($0.r, skin.fillRGB.0), green: channel($0.g, skin.fillRGB.1), blue: channel($0.b, skin.fillRGB.2), alpha: 1) }
            ?? color(skin.fillRGB)
        let stroke = color(skin.strokeRGB)
        let widthPt = CGFloat(skin.strokeWidth48) * 0.60        // atlas glyph scale
        func shadowed(_ body: () -> Void) {
            c.saveGState()
            c.setShadow(offset: CGSize(width: 0, height: -10), blur: 18, color: CGColor(gray: 0, alpha: 0.35))
            c.beginTransparencyLayer(auxiliaryInfo: nil)
            body()
            c.endTransparencyLayer()
            c.restoreGState()
        }
        func fillStroke(_ p: CGPath, width: CGFloat) {
            shadowed {
                c.setFillColor(fill); c.setStrokeColor(stroke); c.setLineWidth(width)
                c.setLineJoin(.round); c.setLineCap(.round)
                c.addPath(p); c.drawPath(using: .fillStroke)
            }
        }
        func strokeOnly(_ p: CGPath, width: CGFloat) {
            shadowed {
                c.setStrokeColor(stroke); c.setLineWidth(width)
                c.setLineJoin(.round); c.setLineCap(.round)
                c.addPath(p); c.strokePath()
            }
        }
        func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> CGPath {
            CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: r, cornerHeight: r, transform: nil)
        }
        func union(_ parts: [CGPath]) -> CGPath {
            let p = CGMutablePath()
            for part in parts { p.addPath(part) }
            return p
        }

        // Design shapes: the Cursor Studio glyphs, fill then stroke exactly
        // as the SVGs draw them, plus Bubblegum's highlight sub-path.
        if let design = CursorDesignShape(stock: s) {
            shadowed {
                c.setFillColor(fill); c.setStrokeColor(stroke); c.setLineWidth(widthPt)
                c.setLineJoin(.round); c.setLineCap(.round)
                c.addPath(design.placedPath()); c.drawPath(using: .fillStroke)
                if let hl = skin.highlightRGB {
                    c.setStrokeColor(color(hl)); c.setLineWidth(CGFloat(skin.highlightWidth48) * design.scale)
                    c.addPath(design.placedHighlightPath()); c.strokePath()
                }
            }
            return [Double(design.anchorPt.x), Double(design.anchorPt.y)]
        }

        // Procedural shapes (no design glyph exists): same 32pt geometry the
        // old atlas shipped, redrawn in the skin's fill/stroke tokens.
        switch s {
        case .arrow, .pointingHand, .openHand, .closedHand:
            return [4.5, 3.0]   // unreachable: handled by the design branch above
        case .iBeam:
            let beam = CGPath(roundedRect: CGRect(x: 14.4, y: 7.4, width: 3.2, height: 17.2), cornerWidth: 0.6, cornerHeight: 0.6, transform: nil)
            let caps = union([CGPath(roundedRect: CGRect(x: 10.4, y: 5.4, width: 11.2, height: 2.8), cornerWidth: 1.2, cornerHeight: 1.2, transform: nil),
                              CGPath(roundedRect: CGRect(x: 10.4, y: 23.8, width: 11.2, height: 2.8), cornerWidth: 1.2, cornerHeight: 1.2, transform: nil)])
            fillStroke(union([beam, caps]), width: widthPt * 0.85)
            return [16, 16]
        case .crosshair:
            let arm = 12.4, gap = 2.6, thick = 2.2
            let parts = [CGRect(x: 16 - thick / 2, y: 16 - arm, width: thick, height: arm - gap),
                         CGRect(x: 16 - thick / 2, y: 16 + gap, width: thick, height: arm - gap),
                         CGRect(x: 16 - arm, y: 16 - thick / 2, width: arm - gap, height: thick),
                         CGRect(x: 16 + gap, y: 16 - thick / 2, width: arm - gap, height: thick)]
            let dot = CGPath(ellipseIn: CGRect(x: 16 - 1.4, y: 16 - 1.4, width: 2.8, height: 2.8), transform: nil)
            let p = CGMutablePath()
            for r in parts { p.addRect(r) }
            p.addPath(dot)
            fillStroke(p, width: widthPt * 0.85)
            return [16, 16]
        case .resizeLeftRight:
            let shaft = CGRect(x: 5.4, y: 14.9, width: 21.2, height: 2.2)
            let headL = CGMutablePath()
            headL.move(to: CGPoint(x: 5.0, y: 16)); headL.addLine(to: CGPoint(x: 10.4, y: 11.7)); headL.addLine(to: CGPoint(x: 10.4, y: 20.3)); headL.closeSubpath()
            let headR = CGMutablePath()
            headR.move(to: CGPoint(x: 27.0, y: 16)); headR.addLine(to: CGPoint(x: 21.6, y: 11.7)); headR.addLine(to: CGPoint(x: 21.6, y: 20.3)); headR.closeSubpath()
            let p = CGMutablePath()
            p.addRect(shaft); p.addPath(headL); p.addPath(headR)
            fillStroke(p, width: widthPt * 0.85)
            return [16, 16]
        case .resizeUpDown:
            let shaft = CGRect(x: 14.9, y: 5.4, width: 2.2, height: 21.2)
            let headT = CGMutablePath()
            headT.move(to: CGPoint(x: 16, y: 5.0)); headT.addLine(to: CGPoint(x: 11.7, y: 10.4)); headT.addLine(to: CGPoint(x: 20.3, y: 10.4)); headT.closeSubpath()
            let headB = CGMutablePath()
            headB.move(to: CGPoint(x: 16, y: 27.0)); headB.addLine(to: CGPoint(x: 11.7, y: 21.6)); headB.addLine(to: CGPoint(x: 20.3, y: 21.6)); headB.closeSubpath()
            let p = CGMutablePath()
            p.addRect(shaft); p.addPath(headT); p.addPath(headB)
            fillStroke(p, width: widthPt * 0.85)
            return [16, 16]
        case .notAllowed:
            let ring = CGPath(ellipseIn: CGRect(x: 6.8, y: 6.8, width: 18.4, height: 18.4), transform: nil)
            let slash = CGMutablePath()
            slash.move(to: CGPoint(x: 9.6, y: 9.6)); slash.addLine(to: CGPoint(x: 22.4, y: 22.4))
            strokeOnly(ring, width: widthPt * 1.2)
            strokeOnly(slash, width: widthPt * 1.2)
            return [16, 16]
        case .contextMenu:
            // The design arrow is the pointer; the card says a menu is open
            // here. The hotspot stays on the arrow tip, not on the card.
            fillStroke(CursorDesignShape.arrow.placedPath(), width: widthPt)
            fillStroke(box(17.4, 17.0, 11.0, 9.4, 2.0), width: widthPt * 0.8)
            shadowed {
                c.setStrokeColor(stroke); c.setLineWidth(1.5); c.setLineCap(.round)
                for i in 0..<3 {
                    c.move(to: CGPoint(x: 19.6, y: 19.6 + CGFloat(i) * 2.4))
                    c.addLine(to: CGPoint(x: 26.2, y: 19.6 + CGFloat(i) * 2.4))
                }
                c.strokePath()
            }
            let a = CursorDesignShape.arrow.anchorPt
            return [Double(a.x), Double(a.y)]
        }
    }
}
