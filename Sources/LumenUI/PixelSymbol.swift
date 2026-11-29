import SwiftUI
import AppKit
import CoreGraphics

/// Finrow binary-alpha treatment using native SF Symbols as source.
/// Bounded cache; tint is applied by SwiftUI, not baked into the raster.
@MainActor private enum PixelSymbolCache {
    static let images: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 256
        cache.totalCostLimit = 512 * 1024
        return cache
    }()

    static func image(_ rawName: String, grid: Int, refined: Bool = false) -> NSImage? {
        let name = IconSymbols.resolve(rawName, fallback: "questionmark")
        let key = "\(name):\(grid):\(refined)" as NSString
        if let image = images.object(forKey: key) { return image }
        // Rasterize the actual SwiftUI SF Symbol, preserving its native
        // silhouette. Supersample first; quantize only the alpha coverage.
        let extent = CGFloat(grid - 2)
        let renderer = ImageRenderer(content:
            Image(systemName: name)
                .resizable()
                .scaledToFit()
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(Color.black)
                .frame(width: extent, height: extent)
                .padding(1)
                .environment(\.colorScheme, .light)
        )
        renderer.scale = 4
        guard let source = renderer.cgImage,
              let ctx = CGContext(data: nil, width: grid, height: grid, bitsPerComponent: 8,
                                  bytesPerRow: grid * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
              let buffer = ctx.data else { return nil }
        let rect = CGRect(x: 0, y: 0, width: CGFloat(grid), height: CGFloat(grid))
        ctx.clear(rect)
        ctx.interpolationQuality = .high
        ctx.draw(source, in: rect)
        let pixels = buffer.bindMemory(to: UInt8.self, capacity: grid * grid * 4)
        var occupied = 0
        for i in 0..<(grid * grid) {
            let offset = i * 4
            // Retain subpixel coverage in Studio. A 17-level alpha mask at
            // Retina resolution preserves thin strokes and holes in SF art.
            let coverage = Int(pixels[offset + 3])
            let alpha: UInt8 = refined ? UInt8(min(255, ((coverage + 8) / 16) * 16)) : (coverage >= 88 ? 255 : 0)
            pixels[offset] = 0; pixels[offset + 1] = 0; pixels[offset + 2] = 0
            pixels[offset + 3] = alpha
            if alpha != 0 { occupied += 1 }
        }
        guard occupied > 0, let cg = ctx.makeImage() else { return nil }
        let image = NSImage(cgImage: cg, size: NSSize(width: CGFloat(grid), height: CGFloat(grid)))
        image.isTemplate = true
        images.setObject(image, forKey: key, cost: grid * grid * 4)
        return image
    }
}

struct PixelSymbol: View {
    let name: String
    let size: CGFloat
    @Environment(\.studioPresentation) private var studio
    init(_ name: String, size: CGFloat = 14) { self.name = name; self.size = size }
    var body: some View {
        let grid = studio ? max(32, Int((size * 2).rounded(.up))) : (size <= 10 ? 12 : size <= 16 ? 16 : size <= 24 ? 20 : 28)
        Group {
            if studio && name == "waveform" {
                StudioWaveGlyph().stroke(style: StrokeStyle(lineWidth: max(1, size / 13), lineCap: .round))
                    .frame(width: size, height: size)
            } else if studio && size <= 12 {
                Image(systemName: IconSymbols.resolve(name, fallback: "questionmark"))
                    .font(.system(size: size, weight: .medium))
                    .symbolRenderingMode(.monochrome)
                    .frame(width: size, height: size)
            } else if let image = PixelSymbolCache.image(name, grid: grid, refined: studio)
                ?? PixelSymbolCache.image(name, grid: grid + 8, refined: studio) {
                Image(nsImage: image).renderingMode(.template).resizable().interpolation(studio ? .high : .none)
                    .frame(width: size, height: size)
            } else {
                Image(systemName: IconSymbols.resolve(name, fallback: "questionmark"))
                    .font(.system(size: size))
            }
        }.accessibilityHidden(true)
    }
}

struct PixelSymbolLabel: View {
    let title: String
    let symbol: String
    init(_ title: String, symbol: String) { self.title = title; self.symbol = symbol }
    var body: some View { HStack(spacing: 6) { PixelSymbol(symbol); Text(title) } }
}

/// Hand-built waveform glyph: snapped center lines and rounded ends preserve
/// the waveform silhouette at actual toolbar size without a binary mask.
private struct StudioWaveGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let levels: [CGFloat] = [0.24, 0.56, 0.86, 0.44, 0.70, 0.28]
        let mid = rect.midY
        for (i, level) in levels.enumerated() {
            let x = rect.minX + (CGFloat(i) + 0.5) * rect.width / CGFloat(levels.count)
            let h = max(1, rect.height * level / 2)
            p.move(to: CGPoint(x: x, y: mid - h))
            p.addLine(to: CGPoint(x: x, y: mid + h))
        }
        return p
    }
}
