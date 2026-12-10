import Metal
import simd
import LumenCore
import LumenProject

public struct UpscaleResult {
    public let texture: MTLTexture
    public let region: SIMD4<Float>            // source px: x, y, w, h
    public let factor: Float
    public let texSize: SIMD2<Float>           // physical size; may exceed region * factor
}

private struct DirectedParams { var srcOrigin: SIMD2<Int32>; var srcSize: SIMD2<Int32>; var outSize: SIMD2<Int32>; var scale: Float; var sharp: Float }
private struct ShockParams { var size: SIMD2<Int32>; var strength: Float; var edgeLo: Float; var edgeHi: Float; var k: Float }
private struct SharpParams { var size: SIMD2<Int32>; var amount: Float }

/// Training-free UI upscaler. Upscales only the visible source region, on a source-aligned lattice, by a quantized factor
/// {2,3,4,5,6,8,10}, as a chain of edge-directed stages (each followed by shock iterations) and a final limited sharpen.
/// The compositor then resamples this texture with Catmull-Rom, so continuous zoom never shimmers.
/// Owned by one render queue. Use a separate instance per consumer (view, loupe): the buffers are reused every call.
public final class Upscaler {
    private let k: FXKernels
    private var sets: [[MTLTexture?]] = [[nil, nil], [nil, nil]]
    /// Cache key covers every input that changes the output: frame, source
    /// texture identity (held strongly so the identifier cannot be reused),
    /// crop, factor and effective params (`effectiveParams` — exactly what
    /// reaches the shaders). The old key omitted source and params, so a
    /// different source or quality setting with the same frame id silently
    /// served stale pixels (measured, not theoretical).
    private var last: (id: UInt64, source: ObjectIdentifier, sourceTex: MTLTexture, region: SIMD4<Int32>,
                       factor: Int, params: UpscaleParams, result: UpscaleResult)?
    /// Sticky rung for `retainedFactor(...)` hysteresis; cleared whenever the
    /// magnification is hostile/dead so re-engagement starts fresh.
    private var rung: Int?

    public init(kernels: FXKernels) { k = kernels }

    /// Available factors. `CameraParams.upscaleMaxFactor` (2...10) caps this
    /// ladder; magnification picks the smallest factor >= the need. Every rung
    /// is real: `stages` multiplies to it, the compute chain writes that many
    /// texels per source pixel, and `UpscaleResult.factor` reports the same
    /// number the shader and compositor use.
    static let ladder = [2, 3, 4, 5, 6, 8, 10]
    static func stages(_ f: Int) -> [Int] {
        // Any out-of-ladder factor still gets an honest single stage whose
        // scale equals the reported factor — never a label the shader ignores.
        switch f { case 2: [2]; case 3: [3]; case 4: [2, 2]; case 5: [5]; case 6: [2, 3]; case 10: [2, 5]; case 8: [2, 2, 2]; default: [max(f, 2)] }
    }

    /// Resolves a real, finite factor. Hostile magnifications (NaN, infinity,
    /// negative) and out-of-range caps can never produce a fake or invalid
    /// factor — they clamp to the nearest honest rung.
    public static func factor(forMagnification m: Double, maxFactor: Int) -> Int {
        let cap = min(max(maxFactor, ladder.first ?? 2), ladder.last ?? 10)
        let ok = ladder.filter { $0 <= cap }
        let lo = ok.first ?? 2, hi = ok.last ?? 2
        // Hostile input must not manufacture work or fake quality: NaN and
        // -inf have no honest magnification, so resolve to the cheapest real
        // rung; +inf really is past every rung, so ceil(+inf) is the top one.
        // (The engagement path still refuses non-finite values outright via
        // `boundedFactor`/`blend`; this only governs direct callers.)
        if m.isNaN || m == -.infinity { return lo }
        if m == .infinity { return hi }
        let need = max(m, Double(lo))
        return ok.first { Double($0) >= need } ?? hi
    }

    /// Geometric-midpoint rung selection used by `retainedFactor`: switch at
    /// sqrt(a*b) between adjacent rungs a/b, so the applied factor over- or
    /// under-samples by at most ~22% (vs up to 50% for ceil at the 2->3 edge,
    /// which minifies the upscaled lattice through mip0 Catmull and shimmers).
    public static func nearestFactor(forMagnification m: Double, maxFactor: Int) -> Int {
        let cap = min(max(maxFactor, ladder.first ?? 2), ladder.last ?? 10)
        let ok = ladder.filter { $0 <= cap }
        let lo = ok.first ?? 2, hi = ok.last ?? 2
        if m.isNaN || m == -.infinity { return lo }
        if m == .infinity { return hi }
        let need = max(m, Double(lo))
        for i in ok.indices.dropFirst() {
            if need < (Double(ok[i - 1]) * Double(ok[i])).squareRoot() { return ok[i - 1] }
        }
        return hi
    }

    /// Whether rung `f` for `region` fits the texture dimension cap (8192 per
    /// side) and the padded-pixel budget. Single home for the arithmetic so
    /// `boundedFactor` and `retainedFactor` can never disagree.
    private static func fits(_ f: Int, region: SIMD4<Int32>, pixelLimit: Int) -> Bool {
        let w = Double(region.z) * Double(f), h = Double(region.w) * Double(f)
        return w <= 8192 && h <= 8192
            && ceil(w / 64) * 64 * ceil(h / 64) * 64 <= Double(pixelLimit)
    }

    /// Select an actual reconstruction rung before allocating a GPU texture.
    /// The limit is in output texels, not source pixels or a decorative zoom label.
    public static func boundedFactor(forMagnification m: Double, maxFactor: Int,
                                     region: SIMD4<Int32>, pixelLimit: Int) -> Int? {
        guard m.isFinite, m > 1, region.x >= 0, region.y >= 0, region.z > 0, region.w > 0,
              pixelLimit > 0 else { return nil }
        let requested = factor(forMagnification: m, maxFactor: maxFactor)
        return ladder.reversed().first { $0 <= requested && fits($0, region: region, pixelLimit: pixelLimit) }
    }

    /// Rung selection with hysteresis for continuous zoom, on this instance
    /// (one render queue, like the class as a whole). Stateless ceil selection
    /// (`boundedFactor`) switches rung the instant magnification crosses an
    /// integer, and a slow zoom hovering there flutters between two lattices —
    /// visible as shimmer. Adjacent-rung switches here require crossing the
    /// geometric boundary by 5% in the new direction; multi-rung jumps (fast
    /// zooms) and any rung the current cap/region/pixel budget cannot allocate
    /// switch immediately, so hysteresis never delays real work or keeps an
    /// unallocatable texture. Hostile magnification clears the retained rung.
    public func retainedFactor(forMagnification m: Double, maxFactor: Int,
                               region: SIMD4<Int32>, pixelLimit: Int) -> Int? {
        guard m.isFinite, m > 1, region.x >= 0, region.y >= 0, region.z > 0, region.w > 0,
              pixelLimit > 0 else { rung = nil; return nil }
        let desired = Self.nearestFactor(forMagnification: m, maxFactor: maxFactor)
        guard let capped = Self.ladder.reversed().first(where: {
            $0 <= desired && Self.fits($0, region: region, pixelLimit: pixelLimit)
        }) else { rung = nil; return nil }
        guard let cur = rung, Self.ladder.contains(cur) else {
            rung = capped; return capped
        }
        if cur == capped { return cur }
        let cap = min(max(maxFactor, Self.ladder.first ?? 2), Self.ladder.last ?? 10)
        // Allocation safety outranks hysteresis — but only when the retained
        // rung itself is no longer allocatable. A retained rung that still
        // fits falls through to the boundary check below in both directions.
        if cur > cap || !Self.fits(cur, region: region, pixelLimit: pixelLimit) {
            rung = capped; return capped
        }
        if let ci = Self.ladder.firstIndex(of: cur), let di = Self.ladder.firstIndex(of: capped),
           abs(di - ci) == 1 {
            let boundary = (Double(min(cur, capped)) * Double(max(cur, capped))).squareRoot()
            let crossed = capped > cur ? m >= boundary * 1.05 : m <= boundary * 0.95
            if !crossed { return cur }
        }
        rung = capped
        return capped
    }

    /// The upscaler engages as soon as source pixels are actually enlarged
    /// (magnification > 1). The old 1.5..2.2 band left a "2x" zoom on the plain
    /// Catmull sample — the advertised factor was not the applied one. A short
    /// ramp avoids a visible pop at the 1:1 crossing; above it the chosen factor
    /// is fully applied, never diluted by a soft raw blend.
    static let engageStart = 1.0
    static let engageEnd = 1.15
    public static func blend(forMagnification m: Double, _ p: UpscaleParams) -> Float {
        guard p.enabled, m.isFinite, engageEnd > engageStart else { return 0 }
        return Float(smoothstep((m - engageStart) / (engageEnd - engageStart)))
    }

    /// The params that actually reach a shader, and therefore the params the
    /// cache key must hold. Sanitising here (not per-shader) is what keeps a
    /// hostile NaN/inf/negative strength from producing NaN pixels: `mix`
    /// with a NaN weight is NaN in every branch, no downstream clamp rescues
    /// it. Ranges preserve each kernel's stated invariant with the shipped
    /// defaults untouched (edgeSharpness 0.85 in [0,2], shock 0.7 in [0,1] so
    /// the shock blend stays convex toward a neighbour colour, sharpen 0.6 in
    /// [0,2]); non-finite values fall to the neutral 0 for their term.
    /// `enabled`, `blendStart/End` and the `maxFactor` cap are engagement /
    /// selection concerns of the caller (`blend`, `boundedFactor`), not pixel
    /// inputs of `upscale`, so they are normalised out of the cache key —
    /// toggling them must not bust (or falsely satisfy) the pixel cache.
    static func effectiveParams(_ p: UpscaleParams) -> UpscaleParams {
        func clamp(_ v: Double, _ lo: Double, _ hi: Double) -> Double {
            v.isFinite ? min(max(v, lo), hi) : lo
        }
        var e = p
        e.enabled = true
        e.blendStart = engageStart
        e.blendEnd = engageEnd
        e.maxFactor = min(max(p.maxFactor, ladder.first ?? 2), ladder.last ?? 10)
        e.edgeSharpness = clamp(p.edgeSharpness, 0, 2)
        e.shock = clamp(p.shock, 0, 1)
        e.shockIterations = min(max(p.shockIterations, 0), 2)
        e.finalSharpen = clamp(p.finalSharpen, 0, 2)
        return e
    }

    /// Integer-aligned source region covering the view plus margin.
    public static func region(center c: SIMD2<Double>, view: SIMD2<Double>, source: SIMD2<Double>, margin: Double = 8) -> SIMD4<Int32> {
        // A degenerate or non-finite source must never yield a negative region:
        // the compute dispatch would write out of bounds.
        // 1e9 is well inside Int32.max and far beyond any real capture.
        let sx = min(max(source.x.isFinite ? source.x : 1, 1), 1e9)
        let sy = min(max(source.y.isFinite ? source.y : 1, 1), 1e9)
        let c0 = SIMD2<Double>(min(max(c.x.isFinite ? c.x : sx / 2, 0), sx),
                               min(max(c.y.isFinite ? c.y : sy / 2, 0), sy))
        let pad = margin.isFinite ? min(max(margin, 0), 1e9) : 8
        let vx = view.x.isFinite ? min(max(view.x, 1), 2e9) : sx
        let vy = view.y.isFinite ? min(max(view.y, 1), 2e9) : sy
        let h = SIMD2(vx, vy) / 2 + pad
        let x0 = min(max((c0.x - h.x).rounded(.down), 0), sx - 1)
        let y0 = min(max((c0.y - h.y).rounded(.down), 0), sy - 1)
        let x1 = min(max((c0.x + h.x).rounded(.up), x0 + 1), sx)
        let y1 = min(max((c0.y + h.y).rounded(.up), y0 + 1), sy)
        let w = min(max(x1 - x0, 1), sx - x0), hh = min(max(y1 - y0, 1), sy - y0)
        return SIMD4(Int32(x0), Int32(y0), Int32(w), Int32(hh))
    }

    /// SMOOTHNESS: snap the crop to a coarse grid so the cache survives a slow
    /// camera move. The grid only grows the crop, so sampled content stays correct.
    public static func quantize(_ region: SIMD4<Int32>, source: SIMD2<Double>, grid: Int32 = 32) -> SIMD4<Int32> {
        // Int64 throughout: Int32(region.x + region.z) traps on hostile input
        // before any clamp runs, and Swift's truncating division is not floor
        // division for negative origins.
        let g = Int64(max(grid, 1))
        func extent(_ v: Double, _ fallback: Int64) -> Int64 {
            guard v.isFinite else { return max(fallback, 1) }
            return max(Int64(min(max(v, -1e9), 1e9)), 1)
        }
        let sx = extent(source.x, Int64(region.x) + Int64(region.z))
        let sy = extent(source.y, Int64(region.y) + Int64(region.w))
        func floorDiv(_ a: Int64) -> Int64 { a >= 0 ? a / g : -((-a + g - 1) / g) }
        func ceilDiv(_ a: Int64) -> Int64 { a >= 0 ? (a + g - 1) / g : a / g }
        var x0 = floorDiv(Int64(region.x)) * g, y0 = floorDiv(Int64(region.y)) * g
        var x1 = min(ceilDiv(Int64(region.x) + Int64(region.z)) * g, sx)
        var y1 = min(ceilDiv(Int64(region.y) + Int64(region.w)) * g, sy)
        x0 = min(max(x0, 0), sx - 1); y0 = min(max(y0, 0), sy - 1)
        x1 = min(max(x1, x0 + 1), sx); y1 = min(max(y1, y0 + 1), sy)
        return SIMD4(Int32(x0), Int32(y0), Int32(x1 - x0), Int32(y1 - y0))
    }

    public func upscale(_ cb: MTLCommandBuffer, source: MTLTexture, region: SIMD4<Int32>, factor: Int,
                        params p: UpscaleParams, frameID: UInt64) throws -> UpscaleResult {
        // Validate before Int32 multiplication or Metal dispatch. This also
        // protects direct callers (CLI/tests), not only the compositor.
        guard Self.ladder.contains(factor), region.x >= 0, region.y >= 0,
              region.z > 0, region.w > 0,
              Int64(region.x) + Int64(region.z) <= Int64(source.width),
              Int64(region.y) + Int64(region.w) <= Int64(source.height),
              Self.boundedFactor(forMagnification: Double(factor), maxFactor: factor,
                                 region: region, pixelLimit: 12_582_912) == factor else {
            throw FXError.noTexture
        }
        let ep = Self.effectiveParams(p)
        let sourceKey = ObjectIdentifier(source)
        if let l = last, l.id == frameID, l.source == sourceKey, l.region == region,
           l.factor == factor, l.params == ep { return l.result }
        last = nil  // a partially encoded failure must not publish an old cache entry
        guard let e = cb.makeComputeCommandEncoder() else { throw FXError.noEncoder }
        // A failed pipeline/texture allocation must not leak an open encoder;
        // the flag lets the mip blit below end the compute encoder first and
        // still guarantee exactly one endEncoding on every path.
        var encoderEnded = false
        defer { if !encoderEnded { e.endEncoding() } }
        e.label = "Upscale x\(factor)"
        var input: MTLTexture = source
        var origin = SIMD2<Int32>(region.x, region.y), size = SIMD2<Int32>(region.z, region.w)
        var cum: Float = 1
        var current: MTLTexture = source, spare: MTLTexture = source

        for (n, s) in Self.stages(factor).enumerated() {
            let out = SIMD2<Int32>(size.x * Int32(s), size.y * Int32(s))
            cum *= Float(s)
            var a = try buffer(n & 1, 0, out), b = try buffer(n & 1, 1, out)
            var dp = DirectedParams(srcOrigin: origin, srcSize: size, outSize: out, scale: Float(s), sharp: Float(ep.edgeSharpness))
            let directed = try k.pipeline("up_directed")
            e.setComputePipelineState(directed)
            e.setTexture(input, index: 0); e.setTexture(a, index: 1)
            e.setBytes(&dp, length: MemoryLayout<DirectedParams>.stride, index: 0)
            k.dispatch(e, pipeline: directed, width: Int(out.x), height: Int(out.y))

            var sp = ShockParams(size: out, strength: Float(ep.shock), edgeLo: 0.04 / cum, edgeHi: 0.25 / cum, k: 30)
            let shock = try k.pipeline("up_shock")
            e.setComputePipelineState(shock)
            // Measured: two shock passes capture ~all of the measured edge
            // gain; four doubled the dispatch count and pushed a 4x/480x270
            // frame to ~14ms. Bound the chain so 60/120/240fps stay deterministic.
            for _ in 0..<ep.shockIterations {
                e.setTexture(a, index: 0); e.setTexture(b, index: 1)
                e.setBytes(&sp, length: MemoryLayout<ShockParams>.stride, index: 0)
                k.dispatch(e, pipeline: shock, width: Int(out.x), height: Int(out.y))
                swap(&a, &b)
            }
            current = a; spare = b
            input = a; origin = .zero; size = out
        }
        if ep.finalSharpen > 0 {
            var sp = SharpParams(size: size, amount: Float(ep.finalSharpen))
            let sharp = try k.pipeline("up_sharpen")
            e.setComputePipelineState(sharp)
            e.setTexture(current, index: 0); e.setTexture(spare, index: 1)
            e.setBytes(&sp, length: MemoryLayout<SharpParams>.stride, index: 0)
            k.dispatch(e, pipeline: sharp, width: Int(size.x), height: Int(size.y))
            swap(&current, &spare)
        }

        // End compute before any other encoder on this buffer, then build the
        // result's mip chain: ceil rung selection can pick a factor above the
        // display magnification, and `contentFS` minifies the upscaled lattice
        // (there a mip0-only Catmull aliases/shimmers during continuous zoom).
        // Level 0 is untouched, so readback/budget consumers see the same pixels.
        e.endEncoding(); encoderEnded = true
        if current.mipmapLevelCount > 1 {
            guard let blit = cb.makeBlitCommandEncoder() else { throw FXError.noEncoder }
            blit.label = "UpscaleMips x\(factor)"
            blit.generateMipmaps(for: current)
            blit.endEncoding()
        }
        let r = UpscaleResult(texture: current, region: SIMD4(Float(region.x), Float(region.y), Float(region.z), Float(region.w)),
                              factor: Float(factor), texSize: SIMD2(Float(current.width), Float(current.height)))
        last = (frameID, sourceKey, source, region, factor, ep, r)
        return r
    }

    /// Growth-only buffers: bounded by ~1.5x the canvas per side, so reallocation stops after warm-up.
    private func buffer(_ set: Int, _ i: Int, _ size: SIMD2<Int32>) throws -> MTLTexture {
        let w = Int(size.x), h = Int(size.y)
        if let t = sets[set][i], t.width >= w, t.height >= h { return t }
        var nw = (max(w, sets[set][i]?.width ?? 0) + 63) & ~63
        var nh = (max(h, sets[set][i]?.height ?? 0) + 63) & ~63
        // Alternating portrait/landscape must not retain the Cartesian product
        // of their maximum dimensions. Products in Int64: `nw * nh` in Int
        // traps before the guard can refuse an oversized request.
        if Int64(nw) * Int64(nh) > 12_582_912 { nw = (w + 63) & ~63; nh = (h + 63) & ~63 }
        guard Int64(nw) * Int64(nh) <= 12_582_912 else { throw FXError.noTexture }
        // Mipmapped: only the final result's chain is generated (see `upscale`),
        // but which ping-pong slot ends final depends on stage parity, so every
        // pooled buffer carries levels. Cost is ~1/3 more texels per pooled
        // buffer, bounded by the same pixel limit above.
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: nw, height: nh, mipmapped: true)
        d.usage = [.shaderRead, .shaderWrite]; d.storageMode = .private
        guard let t = k.device.makeTexture(descriptor: d) else { throw FXError.noTexture }
        sets[set][i] = t
        return t
    }
}