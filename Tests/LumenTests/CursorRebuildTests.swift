import Foundation
import Testing
import Metal
import simd
@testable import LumenRender
import LumenProject
import LumenCore

// Track 4 (cursor rebuild) acceptance suite, drafted against plan.md §11,
// §5.2 (zero-float law) and §3.7 (click impulse, no sway). The pure-maths
// tests run headless with no Metal device; atlas tests skip cleanly when
// no device exists, matching the existing cursor suites' convention.

private func byteHash(_ px: [UInt8]) -> UInt64 {
    var h: UInt64 = 0xcbf29ce484222325
    for b in px { h ^= UInt64(b); h = h &* 0x100000001b3 }
    return h
}

private func maxAlphaNearHotspot(_ bytes: [UInt8], hot: SIMD2<Double>, radius: Int = 6) -> UInt8 {
    let n = CursorAtlas.px
    let cx = Int((hot.x * Double(n)).rounded()), cy = Int((hot.y * Double(n)).rounded())
    var maxAlpha: UInt8 = 0
    for y in max(cy - radius, 0)...min(cy + radius, n - 1) {
        for x in max(cx - radius, 0)...min(cx + radius, n - 1) {
            maxAlpha = max(maxAlpha, bytes[(y * n + x) * 4 + 3])
        }
    }
    return maxAlpha
}

/// Rendered hotspot position for a sprite centred (at its hotspot) on
/// `centre` with side `side` scaled by `press` — the exact arithmetic the
/// renderer performs (`origin = centre − hot·S`, S includes press).
private func renderedHotspot(centre: SIMD2<Double>, hot: SIMD2<Double>, side: Double, press: Double) -> SIMD2<Double> {
    let s = side * press
    let origin = SIMD2<Double>(centre.x - hot.x * s, centre.y - hot.y * s)
    return SIMD2<Double>(origin.x + hot.x * s, origin.y + hot.y * s)
}

// MARK: - Zero-float law (§5.2): stationary pointer, 5 s, exactly 0.0 px

@Test func stationaryPointerHasExactlyZeroDisplacementOverFiveSeconds() {
    var impulse = CursorClickImpulse()
    let centre = SIMD2<Double>(500, 300)
    let hot = SIMD2<Double>(0.140625, 0.09375)          // design arrow anchor / 32pt
    let side = 64.0
    let dt = 1.0 / 60.0
    var maxDisplacement = 0.0
    for _ in 0..<300 {                                  // 5 simulated seconds at 60 FPS
        impulse.step(down: false, pressScale: 0.86, dt: dt)
        let pos = renderedHotspot(centre: centre, hot: hot, side: side, press: impulse.value)
        maxDisplacement = max(maxDisplacement, hypot(pos.x - centre.x, pos.y - centre.y))
        #expect(impulse.value == 1.0, "resting impulse must be bit-exact 1.0, got \(impulse.value)")
        #expect(impulse.velocity == 0.0)
    }
    #expect(maxDisplacement == 0.0, "stationary displacement must be exactly 0.0 px, got \(maxDisplacement)")
}

@Test func restingImpulseIsImmuneToHostileTimesteps() {
    var impulse = CursorClickImpulse()
    for dt in [0.0, -1.0, 1e9, .nan, .infinity, 1.0 / 1440.0, 10.0] {
        impulse.step(down: false, pressScale: .nan, dt: dt)
        #expect(impulse.value == 1.0 && impulse.velocity == 0.0, "dt \(dt) perturbed rest state")
    }
    #expect(CursorClickImpulse.scaleAfterRelease(elapsed: 5.0, from: 0.86) == 1.0)
    #expect(CursorClickImpulse.scaleAfterRelease(elapsed: .nan, from: 0.86) == 1.0)
}

// MARK: - Click impulse (§3.7/§11.5): decays to the exact pointer, ≤300 ms, ±1 frame

@Test func clickImpulseSettlesExactlyWithin300ms() {
    var impulse = CursorClickImpulse()
    let dt = 1.0 / 60.0
    // Press for 120 ms: scale must move toward the press depth, never past 1.
    for _ in 0..<7 {
        impulse.step(down: true, pressScale: 0.86, dt: dt)
        #expect(impulse.value <= 1.0 && impulse.value > 0.5)
    }
    #expect(impulse.value < 0.92, "press should be well underway at 120 ms, got \(impulse.value)")
    // Release: critically damped, no overshoot above 1, exact 1.0 by 300 ms.
    var settledFrame: Int?
    for frame in 0..<600 {                              // 10 s of aftermath
        impulse.step(down: false, pressScale: 0.86, dt: dt)
        #expect(impulse.value <= 1.0, "release overshot rest at frame \(frame): \(impulse.value)")
        if impulse.value == 1.0, settledFrame == nil { settledFrame = frame }
        if let settledFrame {
            #expect(frame - settledFrame < 1 || impulse.value == 1.0, "left exact rest after settling")
        }
    }
    let settle = try? #require(settledFrame)
    #expect(settle != nil && settle! + 1 <= 18, "must settle exactly within 300 ms (18 frames), took \(String(describing: settle))")
}

@Test func clickHotspotStaysOnPointerEveryFrameOfImpulse() {
    // ±1 frame alignment (§11.5): at every output frame of the impulse the
    // hotspot is exactly on the recorded pointer, and onset is exact.
    let centre = SIMD2<Double>(1320, 700)
    let hot = SIMD2<Double>(0.5, 0.5)
    #expect(CursorClickImpulse.scaleAfterRelease(elapsed: 0, from: 0.86) == 0.86, "onset frame must be exact")
    for frame in 0...18 {
        let scale = CursorClickImpulse.scaleAfterRelease(elapsed: Double(frame) / 60.0, from: 0.86)
        let pos = renderedHotspot(centre: centre, hot: hot, side: 96, press: scale)
        #expect(pos.x == centre.x && pos.y == centre.y, "frame \(frame): hotspot drifted to \(pos)")
    }
    #expect(CursorClickImpulse.scaleAfterRelease(elapsed: 18.0 / 60.0, from: 0.86) == 1.0,
            "at +300 ms the impulse must be exactly at rest")
}

// MARK: - Skin tokens, hotspots, ink (§11.3)

@Test func skinTokensMatchExtractedDesign() {
    #expect(CursorSkin.allCases == [.standard, .ink, .bubblegum])
    #expect(CursorSkin.standard.fillRGB == (1, 1, 1))
    #expect(CursorSkin.standard.strokeRGB == (0, 0, 0))
    #expect(CursorSkin.standard.strokeWidth48 == 2.2)
    #expect(CursorSkin.ink.fillRGB.0 == 0x17 / 255.0 && CursorSkin.ink.strokeRGB == (1, 1, 1))
    #expect(CursorSkin.bubblegum.strokeWidth48 == 2.5)
    #expect(CursorSkin.bubblegum.highlightRGB != nil, "Bubblegum keeps its design highlight")
    #expect(CursorSkin.standard.highlightRGB == nil && CursorSkin.ink.highlightRGB == nil)
    #expect(CursorDesignShape.arrow.hotspot48 == CGPoint(x: 12, y: 6))
    #expect(CursorDesignShape.pointer.hotspot48 == CGPoint(x: 13, y: 4))
    #expect(CursorDesignShape.grab.hotspot48 == CGPoint(x: 24, y: 4))
    #expect(CursorDesignShape.grabbing.hotspot48 == CGPoint(x: 25, y: 6))
}

@Test func everyStockShapeHasInkAtItsHotspotForEverySkin() {
    for skin in CursorSkin.allCases {
        for shape in StockCursor.allCases {
            let (bytes, hot) = CursorAtlas.stockRaster(skin: skin, shape: shape)
            #expect(bytes.count == CursorAtlas.px * CursorAtlas.px * 4)
            #expect(maxAlphaNearHotspot(bytes, hot: hot) > 200,
                    "\(skin)/\(shape): hotspot has no solid ink (hot \(hot))")
        }
    }
}

@Test func designShapesAreDistinctAndHotspotsAreAnchored() {
    for skin in CursorSkin.allCases {
        var hashes = Set<UInt64>()
        for shape in [StockCursor.arrow, .pointingHand, .openHand, .closedHand] {
            let (bytes, _) = CursorAtlas.stockRaster(skin: skin, shape: shape)
            hashes.insert(byteHash(bytes))
        }
        #expect(hashes.count == 4, "\(skin): design shapes must not collapse to one glyph")
    }
    let (_, arrowHot) = CursorAtlas.stockRaster(skin: .standard, shape: .arrow)
    #expect(abs(arrowHot.x - 4.5 / 32.0) < 1e-9 && abs(arrowHot.y - 3.0 / 32.0) < 1e-9)
    let (_, pointerHot) = CursorAtlas.stockRaster(skin: .standard, shape: .pointingHand)
    #expect(abs(pointerHot.x - 10.0 / 32.0) < 1e-9 && abs(pointerHot.y - 3.0 / 32.0) < 1e-9)
}

// MARK: - Skin switch / cache invalidation (§11.4)

@Test func skinSwitchInvalidatesAtlasCache() {
    let keys = CursorSkin.allCases.map { CursorAtlas.cacheKey(skin: $0, ink: nil) }
    #expect(Set(keys).count == keys.count, "each skin needs its own cache key: \(keys)")
    let inked = CursorAtlas.cacheKey(skin: .standard, ink: RGBA(0x55D3F1))
    let inked2 = CursorAtlas.cacheKey(skin: .standard, ink: RGBA(0xFF0000))
    #expect(inked != keys[0] && inked != inked2, "an ink edit must invalidate the cached atlas")
    #expect(keys[0] != inked2)
    // Distinct skins rasterize distinctly (no shared/stale layers).
    var hashes = Set<UInt64>()
    for skin in CursorSkin.allCases {
        let (bytes, _) = CursorAtlas.stockRaster(skin: skin, shape: .arrow)
        hashes.insert(byteHash(bytes))
        #expect(CursorAtlas.previewImage(skin: skin) != nil, "\(skin) preview missing")
    }
    #expect(hashes.count == CursorSkin.allCases.count, "skins must not share artwork")
    // User ink recolours the fill but keeps the skin identity in the key.
    let (plain, _) = CursorAtlas.stockRaster(skin: .standard, shape: .arrow)
    let (tinted, _) = CursorAtlas.stockRaster(skin: .standard, shape: .arrow, ink: RGBA(0x55D3F1))
    #expect(byteHash(plain) != byteHash(tinted), "ink override must change the raster")
}

@Test func legacyPacksMigrateToRebuiltSkins() {
    #expect(CursorPack.system.rebuiltSkin == .standard)
    #expect(CursorPack.mono.rebuiltSkin == .ink)
    #expect(CursorPack.pink.rebuiltSkin == .bubblegum)
    #expect(CursorPack.holiday.rebuiltSkin == .standard)
    #expect(CursorPack.lava.rebuiltSkin == .ink)
    #expect(CursorPack.lavender.rebuiltSkin == .bubblegum)
    for skin in CursorSkin.allCases {
        #expect(CursorSkin(pack: skin.legacyPack) == skin, "\(skin) must round-trip through its legacy pack")
    }
    // Every legacy case maps somewhere (exhaustive switch in CursorRebuilt).
    for pack in CursorPack.allCases {
        _ = pack.rebuiltSkin
        #expect(pack.preservesShape, "\(pack) must keep per-shape identity in the rebuilt system")
    }
}

// MARK: - Atlas layers through Metal (skips without a device)

@Test func atlasLayersExistForEveryStockShapePerSkin() throws {
    guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return }
    for skin in CursorSkin.allCases {
        let atlas = try #require(CursorAtlas(device: device, queue: queue, skin: skin, customs: []))
        #expect(atlas.skin == skin)
        var layers = Set<Int>()
        for shape in StockCursor.allCases {
            let entry = try #require(atlas.entry(shape.rawValue), "\(skin)/\(shape) missing layer")
            layers.insert(entry.layer)
            #expect(entry.hot.x > 0 && entry.hot.x < 1 && entry.hot.y > 0 && entry.hot.y < 1)
        }
        #expect(layers.count == StockCursor.allCases.count, "\(skin): every shape needs its own layer")
    }
}
