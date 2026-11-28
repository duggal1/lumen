import Foundation
import CoreGraphics
import AppKit
import Testing
import LumenCore
import LumenProject
@testable import LumenDirector
@testable import LumenRender
import LumenAudio

@Suite struct CoreRecoveryAcceptanceTests {
    @Test func delayedFocusNeverBackdatesTypingShot() throws {
        let rect = AXFrame(x: 1200, y: 400, w: 300, h: 40,
                           anchor: FocusAnchor(epoch: 2, sampledAt: 2.3, resolved: true))
        let events = [
            InputEvent(t: 2, kind: .keyDown, keyCode: 7),
            InputEvent(t: 2.3, kind: .keyDown, keyCode: 8, axFrameIndex: 1)
        ]
        let shot = try #require(TypingFocus.shots(events: events, ax: [rect], traces: [],
            W: 1920, H: 1080, b: 2, trimStart: 0, trimEnd: 5).first)
        #expect(shot.t0 == 2.3)
        #expect(shot.field.midX == 1350)
    }

    @Test func focusClockNormalizesBothTimestamps() {
        var ax = AXFrame(x: 100, y: 100, w: 200, h: 40,
                         anchor: FocusAnchor(epoch: 1, sampledAt: 1002.25, resolved: true))
        ax.sampledAt = 1002.25
        let source = ax.relativeToRecording(origin: 1000)
        #expect(source.sampledAt == 2.25)
        #expect(source.anchor?.sampledAt == 2.25)
        #expect(ax.anchor?.sampledAt == 1002.25)
    }

    @Test func passiveEventsNeverGenerateAutomaticShots() {
        let source = SourceInfo(width: 1920, height: 1080, fps: 60, duration: 5,
                                backingScale: 2, originX: 0, originY: 0)
        let events = (0..<40).map { InputEvent(t: Double($0) / 10, kind: .move, x: 1600, y: 200) }
        let tl = Director.derive(Timeline(duration: 5), input: DirectorInput(events: events, source: source, vad: [1...4]), revision: 1)
        #expect(tl.zoom.isEmpty)
    }

    @Test func missingViewportEvidenceKeepsFullFrame() {
        let full = PxRect(x: 0, y: 0, w: 1920, h: 1080)
        let zero = PxRect(x: 0, y: 0, w: 0, h: 0)
        let observations = (0..<20).map { ViewportSample(ViewportRecord(t: Double($0) / 10,
            flags: [.browserFront], window: full, web: zero)) }
        let result = CropPlanner.plan(samples: observations, inputs: CropInputs(keys: [], uiClicks: []),
            duration: 2, source: full, settings: CropSettings())
        #expect(result.track.rects.count == 1)
        #expect(result.track.rect(at: 1).w == 1920)
        #expect(result.track.rect(at: 1).h == 1080)
    }

    @Test func stockCursorHotspotsAndRasterBoundsAreFinite() {
        for pack in CursorPack.allCases {
            for shape in StockCursor.allCases {
                let (bytes, hot) = CursorAtlas.stockRaster(pack: pack, shape: shape)
                #expect(bytes.count == CursorAtlas.px * CursorAtlas.px * 4)
                #expect(hot.x.isFinite && hot.y.isFinite)
                #expect((0...1).contains(hot.x) && (0...1).contains(hot.y))
                #expect(stride(from: 3, to: bytes.count, by: 4).contains { bytes[$0] > 128 })
            }
        }
    }

    @Test func asymmetricRetinaCursorPreservesTopLeftAndLogicalHotspot() throws {
        let width = 32, height = 32
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        for y in 2..<10 { for x in 2..<10 {
            let i = (y * width + x) * 4
            rgba[i] = 255; rgba[i + 3] = 255
        } }
        let provider = try #require(CGDataProvider(data: Data(rgba) as CFData))
        let image = try #require(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let png = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        let cursor = CustomCursor(id: 1000, png: png, hot: SIMD2(3, 3), logicalSize: SIMD2(16, 16))
        let (bytes, hot) = try #require(CursorAtlas.customRaster(cursor))
        #expect(abs(hot.x - 3.0 / 16) < 0.0001)
        #expect(abs(hot.y - 3.0 / 16) < 0.0001)
        let n = CursorAtlas.px
        let x = Int(hot.x * Double(n)), y = Int(hot.y * Double(n))
        #expect(bytes[(y * n + x) * 4 + 3] > 180)
        #expect(bytes[((n - 1 - y) * n + x) * 4 + 3] < 20)
    }

    @Test func neuralPreviewIsCanonicalOnlyWhenMicrophoneIsActive() {
        let mic = AudioMixer(mic: [0.2, -0.1], micOffset: 0, system: nil, systemOffset: 0)
        let system = AudioMixer(mic: nil, micOffset: 0, system: [0.2], systemOffset: 0)
        var tl = Timeline(duration: 1)
        tl.audio = tl.audio.studioPolicy()
        #expect(mic.requiresCanonicalPreview(tl))
        #expect(!system.requiresCanonicalPreview(tl))
        tl.audio.micMode = .off
        #expect(!mic.requiresCanonicalPreview(tl))
    }
}
