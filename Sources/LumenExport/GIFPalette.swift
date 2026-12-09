import Foundation
import CoreVideo

/// Two-pass GIF palette generation, reimplemented natively (concepts only —
/// no FFmpeg binary ships in the app, and none is invoked here).
///
/// Pass 1 renders every frame once and accumulates a 15-bit colour histogram
/// over the whole animation. One global median-cut palette (≤256 colours)
/// is derived from that histogram. Pass 2 re-renders deterministically,
/// remaps every pixel to its nearest global-palette colour, and only then
/// hands ≤256-colour frames to ImageIO. Because the palette is global, a
/// colour that does not change between frames maps to the identical colour
/// in every frame — no per-frame palette pumping/flicker, which is the
/// defect of the previous single-pass path (ImageIO quantizing each frame
/// independently).

struct GIFRGB: Equatable, Sendable {
    let r, g, b: UInt8
}

/// Accumulates a weighted 5-bits-per-channel histogram across frames.
struct GIFPaletteBuilder {
    private var counts = [UInt64](repeating: 0, count: 32_768)
    private(set) var sampledPixels: UInt64 = 0

    mutating func addFrame(pixelBuffer pb: CVPixelBuffer) {
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb)?.assumingMemoryBound(to: UInt8.self) else { return }
        // 32BGRA as produced by FrameImage.makeBuffer: B,G,R,A.
        addFrame(base: base, stride: CVPixelBufferGetBytesPerRow(pb),
                 width: CVPixelBufferGetWidth(pb), height: CVPixelBufferGetHeight(pb),
                 redOffset: 2, greenOffset: 1, blueOffset: 0)
    }

    mutating func addFrameRGBA(_ rgba: [UInt8], width: Int, height: Int) {
        guard width > 0, height > 0, rgba.count == width * height * 4 else { return }
        for y in 0..<height {
            for x in 0..<width {
                let o = (y * width + x) * 4
                let idx = (Int(rgba[o]) >> 3) << 10 | (Int(rgba[o + 1]) >> 3) << 5 | (Int(rgba[o + 2]) >> 3)
                counts[idx] += 1
            }
        }
        sampledPixels += UInt64(width) * UInt64(height)
    }

    mutating func addFrame(base: UnsafePointer<UInt8>, stride: Int, width: Int, height: Int,
                           redOffset: Int, greenOffset: Int, blueOffset: Int) {
        guard width > 0, height > 0, stride > 0 else { return }
        for y in 0..<height {
            let row = base.advanced(by: y * stride)
            for x in 0..<width {
                let o = x * 4
                let idx = (Int(row[o + redOffset]) >> 3) << 10
                    | (Int(row[o + greenOffset]) >> 3) << 5
                    | (Int(row[o + blueOffset]) >> 3)
                counts[idx] += 1
            }
        }
        sampledPixels += UInt64(width) * UInt64(height)
    }

    /// Deterministic weighted median cut over histogram bins. Bins are
    /// represented by their 5→8-bit expanded centre colour, so palette
    /// entries can differ from source colours by at most the bin width.
    func palette(maxColors: Int) -> [GIFRGB] {
        let limit = min(max(maxColors, 1), 256)
        struct Entry { let r5, g5, b5: Int; let count: UInt64; let r, g, b: Int }
        var entries: [Entry] = []
        entries.reserveCapacity(counts.count)
        for idx in counts.indices where counts[idx] > 0 {
            let r5 = (idx >> 10) & 31, g5 = (idx >> 5) & 31, b5 = idx & 31
            let expand: (Int) -> Int = { ($0 << 3) | ($0 >> 2) }
            entries.append(Entry(r5: r5, g5: g5, b5: b5, count: counts[idx],
                                 r: expand(r5), g: expand(g5), b: expand(b5)))
        }
        guard !entries.isEmpty else { return [] }

        func channelRange(_ box: [Int]) -> (r: Int, g: Int, b: Int, total: UInt64) {
            var rMin = Int.max, rMax = Int.min, gMin = Int.max, gMax = Int.min, bMin = Int.max, bMax = Int.min
            var total: UInt64 = 0
            for i in box {
                let e = entries[i]
                rMin = min(rMin, e.r5); rMax = max(rMax, e.r5)
                gMin = min(gMin, e.g5); gMax = max(gMax, e.g5)
                bMin = min(bMin, e.b5); bMax = max(bMax, e.b5)
                total += e.count
            }
            return (rMax - rMin, gMax - gMin, bMax - bMin, total)
        }

        var boxes: [[Int]] = [Array(entries.indices)]
        while boxes.count < limit {
            var bestIndex = -1, bestRange = -1
            var bestTotal: UInt64 = 0
            for (i, box) in boxes.enumerated() where box.count > 1 {
                let range = channelRange(box)
                let widest = max(range.r, range.g, range.b)
                if widest > bestRange || (widest == bestRange && range.total > bestTotal) {
                    bestIndex = i; bestRange = widest; bestTotal = range.total
                }
            }
            guard bestIndex >= 0, bestRange > 0 else { break }
            let box = boxes[bestIndex]
            let range = channelRange(box)
            // Channel with the widest spread; ties break R, then G, then B.
            let keys: [KeyPath<Entry, Int>] = [\.r5, \.g5, \.b5]
            let channelValue = [range.r, range.g, range.b]
            let channel = channelValue.firstIndex(of: channelValue.max()!)!
            let key = keys[channel]
            let sorted = box.sorted { a, b in
                let ea = entries[a], eb = entries[b]
                if ea[keyPath: key] != eb[keyPath: key] { return ea[keyPath: key] < eb[keyPath: key] }
                if ea.r5 != eb.r5 { return ea.r5 < eb.r5 }
                if ea.g5 != eb.g5 { return ea.g5 < eb.g5 }
                if ea.b5 != eb.b5 { return ea.b5 < eb.b5 }
                return a < b
            }
            // Split at the count-weighted median (never at a box edge).
            let half = bestTotal / 2
            var cumulative: UInt64 = 0
            var split = sorted.count / 2
            for (i, entryIndex) in sorted.enumerated() {
                cumulative += entries[entryIndex].count
                if cumulative >= half { split = min(max(i + 1, 1), sorted.count - 1); break }
            }
            boxes[bestIndex] = Array(sorted[..<split])
            boxes.insert(Array(sorted[split...]), at: bestIndex + 1)
        }

        return boxes.map { box in
            var total: UInt64 = 0, r: UInt64 = 0, g: UInt64 = 0, b: UInt64 = 0
            for i in box {
                let e = entries[i]
                total += e.count
                r += UInt64(e.r) * e.count; g += UInt64(e.g) * e.count; b += UInt64(e.b) * e.count
            }
            guard total > 0 else { return GIFRGB(r: 0, g: 0, b: 0) }
            let half = total / 2
            return GIFRGB(r: UInt8((r + half) / total), g: UInt8((g + half) / total), b: UInt8((b + half) / total))
        }
    }
}

/// Maps colours to palette entries through a 32K-entry cache keyed by the
/// 15-bit colour bin, so a full frame costs one table lookup per pixel
/// after the first occurrence of each bin.
struct GIFPaletteMapper {
    let palette: [GIFRGB]
    private var cache: [Int16]

    init(palette: [GIFRGB]) {
        self.palette = palette.isEmpty ? [GIFRGB(r: 0, g: 0, b: 0)] : palette
        cache = [Int16](repeating: -1, count: 32_768)
    }

    mutating func nearestIndex(r: UInt8, g: UInt8, b: UInt8) -> Int {
        let bin = (Int(r) >> 3) << 10 | (Int(g) >> 3) << 5 | (Int(b) >> 3)
        if cache[bin] >= 0 { return Int(cache[bin]) }
        // Query with the bin centre (5→8-bit expansion), matching the
        // histogram representation the palette was built from.
        let rq = (bin >> 10 & 31) << 3 | ((bin >> 10 & 31) >> 2)
        let gq = (bin >> 5 & 31) << 3 | ((bin >> 5 & 31) >> 2)
        let bq = (bin & 31) << 3 | ((bin & 31) >> 2)
        var best = 0, bestDistance = Int.max
        for (i, c) in palette.enumerated() {
            let dr = rq - Int(c.r), dg = gq - Int(c.g), db = bq - Int(c.b)
            // Luminance-weighted squared distance (30/59/11), deterministic.
            let distance = 30 * dr * dr + 59 * dg * dg + 11 * db * db
            if distance < bestDistance { bestDistance = distance; best = i }
        }
        cache[bin] = Int16(best)
        return best
    }

    mutating func mappedColor(r: UInt8, g: UInt8, b: UInt8) -> GIFRGB {
        palette[nearestIndex(r: r, g: g, b: b)]
    }

    /// Rewrites a 32BGRA pixel buffer in place with palette colours.
    /// Alpha is forced opaque: GIF delivery here is an opaque animation
    /// (the renderer's transparent flag is off for GIF).
    mutating func remap(pixelBuffer pb: CVPixelBuffer) {
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        guard let base = CVPixelBufferGetBaseAddress(pb)?.assumingMemoryBound(to: UInt8.self) else { return }
        remap(base: base, stride: CVPixelBufferGetBytesPerRow(pb),
              width: CVPixelBufferGetWidth(pb), height: CVPixelBufferGetHeight(pb))
    }

    mutating func remap(base: UnsafeMutablePointer<UInt8>, stride: Int, width: Int, height: Int) {
        guard width > 0, height > 0, stride > 0 else { return }
        for y in 0..<height {
            let row = base.advanced(by: y * stride)
            for x in 0..<width {
                let o = x * 4
                let mapped = mappedColor(r: row[o + 2], g: row[o + 1], b: row[o])
                row[o] = mapped.b; row[o + 1] = mapped.g; row[o + 2] = mapped.r; row[o + 3] = 255
            }
        }
    }
}

/// GIF frame delays are integer centiseconds. Passing `1.0 / fps` for every
/// frame makes the encoder round each delay the same way (15 fps becomes
/// a steady 7cs ≈ 14.3 fps). Distributing the rounding error cumulatively
/// keeps the average rate exact: 15 fps alternates 7/6cs.
enum GIFTiming {
    static func delayCentiseconds(frame: Int, fps: Int) -> Int {
        cumulativeCentiseconds(frames: frame + 1, fps: fps) - cumulativeCentiseconds(frames: frame, fps: fps)
    }

    static func totalCentiseconds(frames: Int, fps: Int) -> Int {
        cumulativeCentiseconds(frames: max(frames, 0), fps: fps)
    }

    private static func cumulativeCentiseconds(frames: Int, fps: Int) -> Int {
        guard fps > 0, frames > 0 else { return 0 }
        return Int((Double(frames) * 100.0 / Double(fps)).rounded())
    }
}

/// Structural proof for a staged GIF before it may replace a previous
/// export: header, canvas size, exact frame count, summed delays close to
/// the requested duration, loop count as requested, and a clean trailer.
/// Catches truncated output (disk-full mid-write, dropped frames) that a
/// successful `CGImageDestinationFinalize` alone does not rule out.
enum GIFProof {
    struct Summary: Equatable, Sendable {
        let frames: Int
        let width: Int
        let height: Int
        let totalDelayCentiseconds: Int
        let loopCount: Int?
    }

    static func verify(url: URL, expectedFrames: Int, width: Int, height: Int, fps: Int, loop: Bool) throws {
        let summary = try inspect(url: url)
        func fail(_ detail: String) -> ExportStageFailure {
            ExportStageFailure(stage: .validate, reason: .proofFailed, detail: detail)
        }
        guard summary.frames == expectedFrames else {
            throw fail("GIF frame count is \(summary.frames), expected \(expectedFrames); the staged file is incomplete.")
        }
        guard summary.width == width, summary.height == height else {
            throw fail("GIF size is \(summary.width)×\(summary.height), expected \(width)×\(height).")
        }
        let expectedDelay = GIFTiming.totalCentiseconds(frames: expectedFrames, fps: fps)
        guard abs(summary.totalDelayCentiseconds - expectedDelay) <= 2 else {
            throw fail("GIF duration is \(summary.totalDelayCentiseconds)cs, expected about \(expectedDelay)cs at \(fps) fps.")
        }
        // Infinite looping requires an explicit NETSCAPE loop count of 0.
        // Play-once may be encoded as loop count 1 or by omitting the
        // looping extension entirely (both mean "do not loop").
        let loopOK = loop ? summary.loopCount == 0 : (summary.loopCount == nil || summary.loopCount == 1)
        guard loopOK else {
            throw fail("GIF loop count is \(String(describing: summary.loopCount)), expected \(loop ? "0 (infinite)" : "absent or 1 (play once)").")
        }
    }

    static func inspect(url: URL) throws -> Summary {
        let data: Data
        do {
            data = try Data(contentsOf: url, options: [.mappedIfSafe])
        } catch {
            throw ExportStageFailure(stage: .validate, reason: .proofFailed,
                                     detail: "Staged GIF could not be read for verification: \(error.localizedDescription)")
        }
        return try data.withUnsafeBytes { raw -> Summary in
            var parser = GIFParser(bytes: raw)
            return try parser.parse()
        }
    }

    private struct GIFParser {
        let bytes: UnsafeRawBufferPointer
        var cursor = 0

        private func fail(_ detail: String) -> ExportStageFailure {
            ExportStageFailure(stage: .validate, reason: .proofFailed, detail: detail)
        }
        private func byte(_ i: Int) -> UInt8 { bytes[i] }
        private func u16le(_ i: Int) -> Int { Int(bytes[i]) | Int(bytes[i + 1]) << 8 }

        private mutating func skipSubBlocks() throws {
            while true {
                guard cursor < bytes.count else { throw fail("GIF ends inside a data sub-block (truncated).") }
                let length = Int(byte(cursor)); cursor += 1
                if length == 0 { return }
                guard cursor + length <= bytes.count else { throw fail("GIF ends inside a data sub-block (truncated).") }
                cursor += length
            }
        }

        mutating func parse() throws -> Summary {
            guard bytes.count >= 14 else { throw fail("GIF file is too small (\(bytes.count) bytes).") }
            let header = String(decoding: (0..<6).map { byte($0) }, as: UTF8.self)
            guard header == "GIF87a" || header == "GIF89a" else {
                throw fail("Staged output is not a GIF (header '\(header)').")
            }
            let width = u16le(6), height = u16le(8)
            guard width > 0, height > 0 else { throw fail("GIF canvas size is invalid.") }
            cursor = 13
            if byte(10) & 0x80 != 0 {
                cursor += 3 * (1 << ((Int(byte(10) & 0x07)) + 1))
            }
            var delays: [Int] = []
            var loopCount: Int?
            var pendingDelay = 0
            while true {
                guard cursor < bytes.count else { throw fail("GIF has no trailer; the staged file is truncated.") }
                let marker = byte(cursor); cursor += 1
                if marker == 0x3B {
                    guard cursor == bytes.count else { throw fail("GIF has trailing data after its trailer.") }
                    guard !delays.isEmpty else { throw fail("GIF contains no frames.") }
                    return Summary(frames: delays.count, width: width, height: height,
                                   totalDelayCentiseconds: delays.reduce(0, +), loopCount: loopCount)
                } else if marker == 0x21 {
                    guard cursor < bytes.count else { throw fail("GIF ends inside an extension block (truncated).") }
                    let label = byte(cursor); cursor += 1
                    if label == 0xF9 {
                        guard cursor + 6 <= bytes.count, byte(cursor) == 4, byte(cursor + 5) == 0 else {
                            throw fail("GIF graphic control extension is malformed.")
                        }
                        pendingDelay = u16le(cursor + 2)
                        cursor += 6
                    } else {
                        if label == 0x01 {
                            throw fail("GIF plain-text extension is unsupported in export proof.")
                        }
                        if label == 0xFF, cursor + 12 <= bytes.count, byte(cursor) == 11 {
                            let app = String(decoding: (1...11).map { byte(cursor + $0) }, as: UTF8.self)
                            if app == "NETSCAPE2.0" || app == "ANIMEXTS1.0" {
                                let p = cursor + 12
                                guard p + 4 <= bytes.count, byte(p) == 3, byte(p + 1) == 1 else {
                                    throw fail("GIF looping extension is malformed.")
                                }
                                loopCount = u16le(p + 2)
                            }
                        }
                        try skipSubBlocks()
                    }
                } else if marker == 0x2C {
                    guard cursor + 9 <= bytes.count else { throw fail("GIF ends inside an image descriptor (truncated).") }
                    let frameWidth = u16le(cursor + 4), frameHeight = u16le(cursor + 6)
                    guard frameWidth > 0, frameHeight > 0,
                          u16le(cursor) + frameWidth <= width,
                          u16le(cursor + 2) + frameHeight <= height else {
                        throw fail("GIF frame rectangle is malformed.")
                    }
                    let packed = byte(cursor + 8)
                    cursor += 9
                    if packed & 0x80 != 0 { cursor += 3 * (1 << ((Int(packed & 0x07)) + 1)) }
                    guard cursor < bytes.count else { throw fail("GIF ends before frame data (truncated).") }
                    let minCode = byte(cursor); cursor += 1
                    guard (2...8).contains(minCode) else { throw fail("GIF LZW minimum code size \(minCode) is invalid.") }
                    try skipSubBlocks()
                    delays.append(pendingDelay)
                    pendingDelay = 0
                } else {
                    throw fail("GIF contains an unknown block marker 0x\(String(marker, radix: 16)).")
                }
            }
        }
    }
}
