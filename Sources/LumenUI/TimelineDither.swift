import AppKit
import CoreGraphics
import Foundation

/// Deterministic viewport raster. Panning is a projection change, not deletion.
final class TimelineDitherRenderer {
    struct Span: Equatable {
        var col0: Int
        var col1: Int
        var hue: Int
        var level: Float
        init(_ c0: Int, _ c1: Int, _ hue: Int, _ level: Float = 1) {
            col0 = c0; col1 = c1; self.hue = hue; self.level = level
        }
    }

    struct Frame: Equatable {
        /// Column spans per lane: 0 clips, 1 zoom, 2 events, 3 voice, 4 music.
        var spans: [[Span]]
        /// Voice peaks per column (0...1), mirrored into the voice band.
        var peaks: [Float]
        /// Real music source peaks, not synthesized decoration.
        var musicPeaks: [Float] = []
        /// Columns carrying a click or tap in the events band.
        var clicks: Set<Int>
        /// The playhead column, or -1.
        var head: Int
        var playing: Bool
        var reduced: Bool
        var dt: Double
        var t: Double
    }

    struct Output {
        let cells: CGImage?
        let glow: CGImage?
        let overlay: CGImage?
        let isWarm: Bool
    }

    static let pitch: CGFloat = 4
    static let cell: CGFloat = 3
    /// Matches `TimelineStrip.Lattice`: 8 pt card inset + 8 pt lattice pad.
    static let inset: CGFloat = 16
    static let top: CGFloat = 24  // the ruler sits above lane zero
    static let laneHeight: CGFloat = 40
    static let lanes = 5
    static let glowPad = 6
    private static let rowsPerLane = Int(laneHeight / pitch) // 10
    private static let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    static let hues: [(Double, Double, Double)] = [
        (0.376, 0.647, 0.980), // 0 clip / blue
        (0.525, 0.937, 0.675), // 1 import / green
        (0.984, 0.573, 0.235), // 2 zoom / orange
        (0.753, 0.518, 0.988), // 3 clicks / violet
        (0.404, 0.910, 0.976), // 4 voice / cyan
        (0.976, 0.659, 0.831), // 5 music / pink
        (0.984, 0.443, 0.522), // 6 cut / rose
        (178 / 255, 186 / 255, 200 / 255), // 7 neutral
    ]
    /// Deeper on paper so dithered cells keep contrast outside graphite chrome.
    static let lightHues: [(Double, Double, Double)] = [
        (0.012, 0.471, 0.906), (0.000, 0.639, 0.227), (0.910, 0.404, 0.000),
        (0.533, 0.282, 0.882), (0.000, 0.627, 0.729), (0.878, 0.212, 0.580),
        (0.886, 0.208, 0.196), (0.557, 0.557, 0.573),
    ]

    let width: CGFloat, height: CGFloat, scale: CGFloat
    let isDark: Bool
    private let cols: Int
    private let rows: Int
    private let colors: [RGB]
    private let ramps: [[RGB]]

    private let cellsWidth: Int, cellsHeight: Int
    private let cells: UnsafeMutablePointer<UInt8>
    private let cellsContext: CGContext, overlayContext: CGContext

    init?(width: CGFloat, height: CGFloat, scale: CGFloat, isDark: Bool) {
        self.width = max(40, width.rounded(.down))
        self.height = height
        self.scale = min(2, max(1, scale))
        self.isDark = isDark
        cols = max(1, Int((self.width - 2 * Self.inset) / Self.pitch))
        rows = Self.rowsPerLane * Self.lanes
        let palette = (0..<8).map { StudioPixelPalette.ramp($0) }
        colors = palette.map { RGB(hex: $0.body) }
        ramps = palette.map { [RGB(hex: $0.dark), RGB(hex: $0.body), RGB(hex: $0.mid), RGB(hex: $0.tip)] }
        cellsWidth = Int((self.width * self.scale).rounded())
        cellsHeight = Int((height * self.scale).rounded())
        cells = .allocate(capacity: cellsWidth * cellsHeight * 4)
        let info = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let c1 = CGContext(data: cells, width: cellsWidth, height: cellsHeight, bitsPerComponent: 8,
                                 bytesPerRow: cellsWidth * 4, space: Self.space, bitmapInfo: info),
              let c3 = CGContext(data: nil, width: cellsWidth, height: cellsHeight, bitsPerComponent: 8,
                                 bytesPerRow: 0, space: Self.space, bitmapInfo: info) else {
            cells.deallocate()
            return nil
        }
        cellsContext = c1; overlayContext = c3
    }

    deinit { cells.deallocate() }

    /// Rasterizes one frame into deterministic cell and seam layers.
    @_optimize(speed)
    func draw(_ f: Frame) -> Output {
        let insetF = Float(Self.inset), topF = Float(Self.top), laneF = Float(Self.laneHeight)
        let pitch = Float(Self.pitch)
        let s = Float(scale)
        let px = s * pitch
        let block = max(1, Int(px.rounded()))
        let cell = max(1, Int((s * Float(Self.cell)).rounded()))
        let xOrigin = insetF + floor((Float(width) - 2 * insetF - Float(cols) * pitch) / 2)
        memset(cells, 0, cellsWidth * cellsHeight * 4)

        // Per-lane column ownership, resolved once per frame.
        var resolved = f.spans.map { spans -> [Int] in
            var row = [Int](repeating: -1, count: cols)
            for span in spans {
                let from = max(0, span.col0), to = min(cols, span.col1)
                guard to > from else { continue }
                for c in from..<to { row[c] = span.hue }
            }
            return row
        }
        // A frame with fewer lanes must never index past the lane table.
        while resolved.count < Self.lanes { resolved.append([Int](repeating: -1, count: cols)) }

        for lane in 0..<Self.lanes {
            let owners = resolved[lane]
            if lane == 3 || lane == 4 {
                let middle = Int((topF + Float(lane) * laneF + laneF / 2) * s)
                let maxSteps = max(1, Int(laneF / pitch / 2))
                let hue = lane == 3 ? 4 : 5
                let color = ramps[hue][2]
                let peaks = lane == 3 ? f.peaks : f.musicPeaks
                for col in owners.indices where owners[col] >= 0 && col < peaks.count {
                    guard peaks[col].isFinite else { continue }
                    let steps = Int((sqrt(min(max(peaks[col], 0), 1)) * Float(maxSteps)).rounded())
                    let x = Int(((xOrigin + Float(col) * pitch) * s).rounded())
                    if steps == 0 {
                        put(x, middle, cell, color.r, color.g, color.b, 190, height: max(1, Int(s)))
                    } else {
                        for row in -steps..<steps {
                            let distance = row < 0 ? -row - 1 : row
                            let shade = steps <= 1 ? 2 : distance == steps - 1 ? 3 : distance == 0 ? 0 : 2
                            let ink = ramps[hue][shade]
                            put(x, middle + row * block, cell, ink.r, ink.g, ink.b, 255)
                        }
                    }
                }
                continue
            }
            for r in 0..<Self.rowsPerLane {
                for col in 0..<cols {
                    var want = owners[col]
                    // Clicks are one tall violet slat in the events band.
                    if lane == 2, f.clicks.contains(col) { want = 3 }

                    let xf = xOrigin + Float(col) * pitch
                    let x0 = Int((xf * s).rounded())
                    let laneTop = topF + Float(lane) * laneF
                    let yf = laneTop + Float(r) * pitch
                    let y0 = Int((yf * s).rounded())
                    guard colors.indices.contains(want) else { continue }
                    let shade = r == 0 ? 3 : (r == 1 || r == Self.rowsPerLane - 1) ? 2 : 1
                    let c = ramps[want][shade]
                    put(x0, y0, cell, c.r, c.g, c.b, 255)
                }
            }
        }
        // The cell context is backed by the raw buffers above.
        // `makeImage()` is copy-on-write, so handing those images to the view
        // would leave CoreAnimation reading memory this renderer owns and
        // frees on replacement. Copy into contexts that own their storage:
        // the returned images must outlive this renderer.
        return Output(cells: ownedImage(cellsContext, width: cellsWidth, height: cellsHeight),
                      glow: nil, overlay: clearOverlay(), isWarm: false)
    }

    private func ownedImage(_ source: CGContext, width: Int, height: Int) -> CGImage? {
        guard let snapshot = source.makeImage(),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: Self.space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(snapshot, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    /// Keep the overlay image contract for consumers; data marks are drawn by
    /// the existing SwiftUI timeline overlays, not by decorative seam strokes.
    private func clearOverlay() -> CGImage? {
        overlayContext.clear(CGRect(x: 0, y: 0, width: cellsWidth, height: cellsHeight))
        return overlayContext.makeImage()
    }

    @_optimize(speed) @inline(__always)
    private func put(_ x0: Int, _ y0: Int, _ size: Int, _ r: Float, _ g: Float, _ b: Float, _ a: Float, height: Int? = nil) {
        let alpha = max(0, min(255, a)), f = alpha / 255
        let pr = UInt8(min(255, r * f)), pg = UInt8(min(255, g * f)), pb = UInt8(min(255, b * f))
        let pa = UInt8(alpha)
        let xe = min(cellsWidth, x0 + size), ye = min(cellsHeight, y0 + (height ?? size))
        guard x0 >= 0, y0 >= 0, x0 < xe, y0 < ye else { return }
        for y in y0..<ye {
            var o = (y * cellsWidth + x0) * 4
            for _ in x0..<xe {
                cells[o] = pr; cells[o + 1] = pg; cells[o + 2] = pb; cells[o + 3] = pa; o += 4
            }
        }
    }

}

private struct RGB {
    let r: Float, g: Float, b: Float
    init(hex: UInt32) {
        r = Float((hex >> 16) & 255); g = Float((hex >> 8) & 255); b = Float(hex & 255)
    }
}