import Foundation
import Testing
import Metal
import simd
@testable import LumenRender
import LumenProject

/// Drafted elite contract for the upscaler (plan.md §8.2), Track 6. Pure-logic
/// selection/cache-key tests need no GPU; GPU tests follow the existing
/// headless readback pattern (no window, no golden files). The GT-fidelity
/// gate compares the real Metal chain against plain bilinear on a
/// box-downscaled text field — the corpus experiment the python harness
/// (Tools/upscaler-harness) runs approximately. If it is red, that is the
/// evidence that no elite claim may be made yet; it must not be weakened
/// to go green.

private enum Elite {
    static func texture(_ device: MTLDevice, _ w: Int, _ h: Int,
                        fill: (Int, Int) -> UInt8) throws -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm,
                                                         width: w, height: h, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]; d.storageMode = .shared
        let t = try #require(device.makeTexture(descriptor: d))
        var px = [UInt8](repeating: 0, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let v = fill(x, y)
                let i = (y * w + x) * 4
                px[i] = v; px[i + 1] = v; px[i + 2] = v; px[i + 3] = 255
            }
        }
        t.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0,
                  withBytes: px, bytesPerRow: w * 4)
        return t
    }

    /// Same-command-buffer blit readback (the HonestyTests pattern): a second
    /// command buffer would copy the texture before the upscale buffer is
    /// even committed and read back unwritten memory.
    static func readback(_ device: MTLDevice, _ cb: MTLCommandBuffer,
                         _ texture: MTLTexture, _ w: Int, _ h: Int) throws -> [UInt8] {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm,
                                                         width: w, height: h, mipmapped: false)
        d.usage = [.shaderRead]; d.storageMode = .shared
        let dst = try #require(device.makeTexture(descriptor: d))
        let blit = try #require(cb.makeBlitCommandEncoder())
        blit.copy(from: texture,
                  sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: w, height: h, depth: 1),
                  to: dst, destinationSlice: 0, destinationLevel: 0,
                  destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        blit.endEncoding(); cb.commit(); cb.waitUntilCompleted()
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        dst.getBytes(&bytes, bytesPerRow: w * 4,
                     from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        return bytes
    }

    static func upscaleAndReadback(_ device: MTLDevice, _ queue: MTLCommandQueue,
                                   up: Upscaler, source: MTLTexture, region: SIMD4<Int32>,
                                   factor: Int, params: UpscaleParams, frameID: UInt64,
                                   outW: Int, outH: Int) throws -> (UpscaleResult, [UInt8]) {
        let cb = try #require(queue.makeCommandBuffer())
        let r = try up.upscale(cb, source: source, region: region,
                               factor: factor, params: params, frameID: frameID)
        let bytes = try readback(device, cb, r.texture, outW, outH)
        return (r, bytes)
    }

    static func makeUpscaler() throws -> (MTLDevice, MTLCommandQueue, Upscaler) {
        let device = try #require(MTLCreateSystemDefaultDevice(), "No Metal device")
        let queue = try #require(device.makeCommandQueue())
        return (device, queue, Upscaler(kernels: try FXKernels(device: device)))
    }

    /// Box (area) downscale by `f`, the capture model the harness uses.
    static func boxDownscale(_ px: [UInt8], _ w: Int, _ h: Int, _ f: Int) -> [UInt8] {
        let ow = w / f, oh = h / f
        var out = [UInt8](repeating: 0, count: ow * oh * 4)
        for y in 0..<oh {
            for x in 0..<ow {
                var s = 0
                for dy in 0..<f {
                    for dx in 0..<f {
                        s += Int(px[((y * f + dy) * w + (x * f + dx)) * 4])
                    }
                }
                let v = UInt8(s / (f * f))
                let i = (y * ow + x) * 4
                out[i] = v; out[i + 1] = v; out[i + 2] = v; out[i + 3] = 255
            }
        }
        return out
    }

    static func plainBilinear(_ src: [UInt8], _ w: Int, _ h: Int, _ f: Int) -> [UInt8] {
        let ow = w * f, oh = h * f
        var out = [UInt8](repeating: 0, count: ow * oh * 4)
        for y in 0..<oh {
            for x in 0..<ow {
                let sx = min(max((Double(x) + 0.5) / Double(f) - 0.5, 0), Double(w - 1))
                let sy = min(max((Double(y) + 0.5) / Double(f) - 0.5, 0), Double(h - 1))
                let x0 = Int(sx.rounded(.down)), y0 = Int(sy.rounded(.down))
                let x1 = min(x0 + 1, w - 1), y1 = min(y0 + 1, h - 1)
                let fx = sx - Double(x0), fy = sy - Double(y0)
                func c(_ xx: Int, _ yy: Int) -> Double { Double(src[(yy * w + xx) * 4]) }
                let v = c(x0, y0) * (1 - fx) * (1 - fy) + c(x1, y0) * fx * (1 - fy)
                     + c(x0, y1) * (1 - fx) * fy + c(x1, y1) * fx * fy
                let i = (y * ow + x) * 4
                let q = UInt8(min(255, max(0, v.rounded())))
                out[i] = q; out[i + 1] = q; out[i + 2] = q; out[i + 3] = 255
            }
        }
        return out
    }

    static func psnr(_ a: [UInt8], _ b: [UInt8]) -> Double {
        var mse = 0.0
        for i in stride(from: 0, to: min(a.count, b.count), by: 4) {
            let d = Double(a[i]) - Double(b[i])
            mse += d * d
        }
        mse /= Double(max(min(a.count, b.count) / 4, 1))
        return mse <= 0 ? .infinity : 10.0 * log10(255.0 * 255.0 / mse)
    }
}

// MARK: - Hostile factor resolution (pure)

@Test func upscalerEliteHostileFactorResolution() {
    // NaN / -inf have no honest magnification: cheapest real rung, never 10x.
    #expect(Upscaler.factor(forMagnification: .nan, maxFactor: 10) == 2)
    #expect(Upscaler.factor(forMagnification: -.infinity, maxFactor: 10) == 2)
    #expect(Upscaler.factor(forMagnification: .nan, maxFactor: 100) == 2)
    // +inf is past every rung: ceil is the cap.
    #expect(Upscaler.factor(forMagnification: .infinity, maxFactor: 10) == 10)
    #expect(Upscaler.factor(forMagnification: .infinity, maxFactor: 4) == 4)
    // Finite behaviour unchanged.
    #expect(Upscaler.factor(forMagnification: 2.5, maxFactor: 8) == 3)
    #expect(Upscaler.factor(forMagnification: 6.5, maxFactor: 8) == 8)
    #expect(Upscaler.factor(forMagnification: 6.5, maxFactor: 6) == 6)
    // Nearest (geometric-midpoint) selection.
    #expect(Upscaler.nearestFactor(forMagnification: 2.4, maxFactor: 10) == 2)
    #expect(Upscaler.nearestFactor(forMagnification: 2.5, maxFactor: 10) == 3)
    #expect(Upscaler.nearestFactor(forMagnification: 3.4, maxFactor: 10) == 3)
    #expect(Upscaler.nearestFactor(forMagnification: 3.5, maxFactor: 10) == 4)
    #expect(Upscaler.nearestFactor(forMagnification: 6.9, maxFactor: 10) == 6)
    #expect(Upscaler.nearestFactor(forMagnification: 7.0, maxFactor: 10) == 8)
    #expect(Upscaler.nearestFactor(forMagnification: 8.9, maxFactor: 10) == 8)
    #expect(Upscaler.nearestFactor(forMagnification: 9.0, maxFactor: 10) == 10)
    #expect(Upscaler.nearestFactor(forMagnification: 9.0, maxFactor: 6) == 6)
    #expect(Upscaler.nearestFactor(forMagnification: .nan, maxFactor: 10) == 2)
    #expect(Upscaler.nearestFactor(forMagnification: .infinity, maxFactor: 10) == 10)
}

@Test func upscalerEliteLadderSweepInvariants() {
    let region = SIMD4<Int32>(0, 0, 64, 64)
    for i in 101...1000 {
        let m = Double(i) / 100.0
        let f = Upscaler.factor(forMagnification: m, maxFactor: 10)
        #expect(Upscaler.ladder.contains(f))
        #expect(Upscaler.stages(f).reduce(1, *) == f)
        let n = Upscaler.nearestFactor(forMagnification: m, maxFactor: 10)
        #expect(Upscaler.ladder.contains(n))
        if m >= 2.0 {
            #expect(abs(log2(Double(n) / m)) <= log2(1.3),
                    "nearest rung \(n) too far from magnification \(m)")
        }
        let b = Upscaler.boundedFactor(forMagnification: m, maxFactor: 10,
                                       region: region, pixelLimit: 12_582_912)
        #expect(b != nil && b! <= f)
        let blend = Upscaler.blend(forMagnification: m, UpscaleParams())
        #expect(blend.isFinite && blend >= 0 && blend <= 1)
    }
    for m in [Double.nan, .infinity, -.infinity, -1e300, 1e300] {
        let blend = Upscaler.blend(forMagnification: m, UpscaleParams())
        #expect(blend.isFinite && blend >= 0 && blend <= 1)
    }
    #expect(Upscaler.blend(forMagnification: 1e300, UpscaleParams()) == 1)
}

@Test func upscalerEliteBoundedFactorRejectsHostileGeometry() {
    let big = 12_582_912
    #expect(Upscaler.boundedFactor(forMagnification: 4, maxFactor: 10,
                                   region: SIMD4(-1, 0, 64, 64), pixelLimit: big) == nil)
    #expect(Upscaler.boundedFactor(forMagnification: 4, maxFactor: 10,
                                   region: SIMD4(0, -1, 64, 64), pixelLimit: big) == nil)
    #expect(Upscaler.boundedFactor(forMagnification: .nan, maxFactor: 10,
                                   region: SIMD4(0, 0, 64, 64), pixelLimit: big) == nil)
    #expect(Upscaler.boundedFactor(forMagnification: .infinity, maxFactor: 10,
                                   region: SIMD4(0, 0, 64, 64), pixelLimit: big) == nil)
    #expect(Upscaler.boundedFactor(forMagnification: 1.0, maxFactor: 10,
                                   region: SIMD4(0, 0, 64, 64), pixelLimit: big) == nil)
    #expect(Upscaler.boundedFactor(forMagnification: 4, maxFactor: 10,
                                   region: SIMD4(0, 0, 0, 64), pixelLimit: big) == nil)
    #expect(Upscaler.boundedFactor(forMagnification: 4, maxFactor: 10,
                                   region: SIMD4(0, 0, 64, 64), pixelLimit: 0) == nil)
}

@Test func upscalerEliteQuantizeSurvivesHostileInput() {
    let hostile = Upscaler.quantize(SIMD4(Int32.max, Int32.min, Int32.max, Int32.max),
                                    source: SIMD2(100, 80))
    #expect(hostile.x >= 0 && hostile.y >= 0 && hostile.z >= 1 && hostile.w >= 1)
    #expect(hostile.x + hostile.z <= 100 && hostile.y + hostile.w <= 80)
    let neg = Upscaler.quantize(SIMD4(-33, -65, 10, 10), source: SIMD2(200, 200))
    #expect(neg.x == 0 && neg.y == 0 && neg.z >= 1 && neg.w >= 1)
    // Normal snap unchanged: floor the origin, ceil the far edge, grow only.
    let normal = Upscaler.quantize(SIMD4(33, 65, 10, 10), source: SIMD2(200, 200))
    #expect(normal == SIMD4(32, 64, 32, 32))
    // Degenerate grids behave as grid=1 (no trap, no resnap).
    let g0 = Upscaler.quantize(SIMD4(10, 10, 20, 20), source: SIMD2(200, 200), grid: 0)
    #expect(g0 == SIMD4(10, 10, 20, 20))
    let gneg = Upscaler.quantize(SIMD4(10, 10, 20, 20), source: SIMD2(200, 200), grid: -7)
    #expect(gneg == SIMD4(10, 10, 20, 20))
    // Non-finite source falls back to the region extent, still in-bounds.
    let nf = Upscaler.quantize(SIMD4(5, 5, 10, 10), source: SIMD2(.nan, .infinity))
    #expect(nf.x >= 0 && nf.y >= 0 && nf.z >= 1 && nf.w >= 1)
}

// MARK: - Effective params (pure)

@Test func upscalerEliteEffectiveParamsAreSanitised() {
    var p = UpscaleParams()
    p.shock = .nan
    #expect(Upscaler.effectiveParams(p).shock == 0)
    p.shock = .infinity
    #expect(Upscaler.effectiveParams(p).shock == 0)
    p.shock = 7
    #expect(Upscaler.effectiveParams(p).shock == 1, "shock must stay a convex blend")
    p.shock = -2
    #expect(Upscaler.effectiveParams(p).shock == 0)
    p.finalSharpen = .infinity
    #expect(Upscaler.effectiveParams(p).finalSharpen == 0)
    p.finalSharpen = 99
    #expect(Upscaler.effectiveParams(p).finalSharpen == 2)
    p.edgeSharpness = 99
    #expect(Upscaler.effectiveParams(p).edgeSharpness == 2)
    p.edgeSharpness = -5
    #expect(Upscaler.effectiveParams(p).edgeSharpness == 0)
    p.shockIterations = 99
    #expect(Upscaler.effectiveParams(p).shockIterations == 2)
    p.shockIterations = -3
    #expect(Upscaler.effectiveParams(p).shockIterations == 0)
    // Shipped defaults pass through except the pre-existing iteration cap.
    let d = Upscaler.effectiveParams(UpscaleParams())
    #expect(d.edgeSharpness == 0.85 && d.shock == 0.7 && d.finalSharpen == 0.6)
    #expect(d.shockIterations == 2)
    // Engagement fields are normalised out of the pixel cache key.
    var off = UpscaleParams(); off.enabled = false; off.blendStart = 9; off.blendEnd = 12
    let e = Upscaler.effectiveParams(off)
    #expect(e.enabled && e.blendStart == Upscaler.engageStart && e.blendEnd == Upscaler.engageEnd)
    #expect(Upscaler.effectiveParams(off) == Upscaler.effectiveParams(UpscaleParams()),
            "non-pixel fields must not fragment the cache")
}

// MARK: - Retained rung hysteresis (instance state, no GPU work)

@Test func upscalerEliteRetainedFactorHysteresis() throws {
    let (_, _, up) = try Elite.makeUpscaler()
    let region = SIMD4<Int32>(0, 0, 64, 64)
    let limit = 12_582_912
    func rf(_ m: Double, _ cap: Int = 10, _ lim: Int = limit) -> Int? {
        up.retainedFactor(forMagnification: m, maxFactor: cap, region: region, pixelLimit: lim)
    }
    #expect(rf(2.0) == 2)
    // Hovering just past the sqrt(6)=2.449 boundary must not flutter.
    #expect(rf(2.50) == 2)
    #expect(rf(2.45) == 2)
    #expect(rf(2.55) == 2)
    #expect(rf(2.60) == 3, "decisive crossing (>= boundary*1.05) switches")
    // Dropping back needs boundary/1.05: 2.40 still belongs to 3x.
    #expect(rf(2.40) == 3)
    #expect(rf(2.30) == 2)
    // Multi-rung jumps are immediate (fast zoom never waits on hysteresis).
    #expect(rf(9.5) == 10)
    // A lowered user cap drops the retained rung immediately.
    #expect(rf(8.0, 4) == 4)
    // Pixel budget overrides retention: nothing fits 10k px at 64x64.
    #expect(rf(3.0, 10, 10_000) == nil)
    // Hostile magnification clears state; next honest value adopts at once.
    #expect(rf(.nan) == nil)
    #expect(rf(2.50) == 3)
}

// MARK: - GPU cache behaviour

@Test func upscalerEliteCacheKeysOnEffectiveParams() throws {
    let (device, queue, up) = try Elite.makeUpscaler()
    let s = 48
    let src = try Elite.texture(device, s, s) { x, _ in x % 4 == 0 ? 255 : 30 }
    func run(_ p: UpscaleParams, _ id: UInt64) throws -> (UpscaleResult, [UInt8]) {
        try Elite.upscaleAndReadback(device, queue, up: up, source: src,
                                     region: SIMD4(0, 0, Int32(s), Int32(s)),
                                     factor: 2, params: p, frameID: id, outW: s * 2, outH: s * 2)
    }
    let base = UpscaleParams()
    var iter2 = base; iter2.shockIterations = 2          // same effective as default 4->2
    var nanShock = base; nanShock.shock = .nan
    var zeroShock = base; zeroShock.shock = 0
    let (a, _) = try run(base, 7001)
    let (b, _) = try run(iter2, 7001)
    #expect(ObjectIdentifier(b.texture as AnyObject) == ObjectIdentifier(a.texture as AnyObject),
            "identical effective params must be a cache hit")
    let (c1, _) = try run(nanShock, 7002)
    let (c2, _) = try run(zeroShock, 7002)
    #expect(ObjectIdentifier(c2.texture as AnyObject) == ObjectIdentifier(c1.texture as AnyObject),
            "NaN shock sanitises to 0 and must hit the 0 entry")
    // A genuinely different effective param is a miss with different pixels.
    var plain = base; plain.shock = 0; plain.shockIterations = 0; plain.finalSharpen = 0
    let (_, plainBytes) = try run(plain, 7003)
    let (p2, baseBytes) = try run(base, 7003)
    #expect(plainBytes != baseBytes, "different effective params served stale pixels")
    // Result texture carries a mip chain for minified sampling (contentFS).
    #expect(p2.texture.mipmapLevelCount > 1)
    #expect(p2.texSize.x >= Float(s * 2))
}

@Test func upscalerEliteCacheRegionChangeMisses() throws {
    let (device, queue, up) = try Elite.makeUpscaler()
    let src = try Elite.texture(device, 64, 64) { x, _ in x == 12 ? 255 : 210 }
    func run(_ region: SIMD4<Int32>) throws -> [UInt8] {
        let (r, bytes) = try Elite.upscaleAndReadback(device, queue, up: up, source: src,
                                                      region: region, factor: 2,
                                                      params: UpscaleParams(), frameID: 7100,
                                                      outW: 96, outH: 96)
        #expect(r.region == SIMD4(Float(region.x), Float(region.y), Float(region.z), Float(region.w)))
        return bytes
    }
    let left = try run(SIMD4(0, 0, 48, 48))
    let shifted = try run(SIMD4(8, 0, 48, 48))
    #expect(left != shifted, "region change under one frame id served the old crop")
}

@Test func upscalerEliteDeterministicWithHostileParams() throws {
    let (device, queue, _) = try Elite.makeUpscaler()
    let kernels = try FXKernels(device: device)
    let src = try Elite.texture(device, 48, 32) { x, y in UInt8((x * 7 + y * 13) % 200 + 20) }
    var hostile = UpscaleParams()
    hostile.shock = 99; hostile.finalSharpen = .nan; hostile.edgeSharpness = .infinity
    hostile.shockIterations = 99
    func run(_ id: UInt64) throws -> [UInt8] {
        let up = Upscaler(kernels: kernels)
        return try Elite.upscaleAndReadback(device, queue, up: up, source: src,
                                            region: SIMD4(0, 0, 48, 32), factor: 4,
                                            params: hostile, frameID: id, outW: 192, outH: 128).1
    }
    let a = try run(1), b = try run(2)
    #expect(a == b, "identical hostile inputs must still be byte-deterministic")
}

// MARK: - GT fidelity gate (the §8.2 corpus experiment, Metal side)

@Test func upscalerEliteMetalBeatsBilinearOnTextFieldGT() throws {
    let (device, queue, up) = try Elite.makeUpscaler()
    // 96x64 text-like GT: 1px stems, 2px stems, AA shoulder (cf. SharpnessField).
    let w = 96, h = 64
    var gt = [UInt8](repeating: 12, count: w * h * 4)
    for y in 8..<56 {
        for x in 4..<92 {
            let c = (x - 4) % 9
            let v: UInt8 = (c == 0 || c == 2 || c == 5 || c == 6) ? 235 : (c == 8 ? 70 : 12)
            let i = (y * w + x) * 4
            gt[i] = v; gt[i + 1] = v; gt[i + 2] = v; gt[i + 3] = 255
        }
    }
    let small = Elite.boxDownscale(gt, w, h, 2)
    let src = try Elite.texture(device, w / 2, h / 2) { x, y in small[(y * (w / 2) + x) * 4] }
    let (_, metal) = try Elite.upscaleAndReadback(device, queue, up: up, source: src,
                                                  region: SIMD4(0, 0, Int32(w / 2), Int32(h / 2)),
                                                  factor: 2, params: UpscaleParams(), frameID: 7200,
                                                  outW: w, outH: h)
    let plain = Elite.plainBilinear(small, w / 2, h / 2, 2)
    let metalPSNR = Elite.psnr(metal, gt)
    let plainPSNR = Elite.psnr(plain, gt)
    print("ELITE-GT f2 metal=\(String(format: "%.2f", metalPSNR))dB bilinear=\(String(format: "%.2f", plainPSNR))dB")
    #expect(metalPSNR >= plainPSNR - 0.25,
            "Metal chain \(metalPSNR)dB must not lose to plain bilinear \(plainPSNR)dB on text GT")
}
