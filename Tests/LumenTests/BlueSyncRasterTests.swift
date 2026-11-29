import Testing
import Foundation
import CoreGraphics
@testable import LumenUI

@Suite("BlueSync raster presentation")
struct BlueSyncRasterTests {
    @Test func occupiedCellsHaveTransparentGutters() throws {
        let renderer = try #require(TimelineDitherRenderer(width: 400, height: 224, scale: 1, isDark: true))
        let frame = TimelineDitherRenderer.Frame(
            spans: [[.init(0, 2, 0)], [], [], [], []], peaks: [], clicks: [],
            head: -1, playing: false, reduced: true, dt: 0, t: 0)
        let image = try #require(renderer.draw(frame).cells)
        let bytes = try #require(image.dataProvider?.data as? Data)
        let row = image.bytesPerRow
        // Compare alpha occupancy within one cell and its one-point gutter.
        // CGContext snapshots may store top-down or bottom-up rows; probe both.
        let y = [24, image.height - 25].first { bytes[$0 * row + 16 * 4 + 3] > 0 }
        let occupiedRow = try #require(y)
        #expect(bytes[occupiedRow * row + 17 * 4 + 3] > 0)
        #expect(bytes[occupiedRow * row + 19 * 4 + 3] == 0)
        #expect(bytes[occupiedRow * row + 20 * 4 + 3] > 0)
        #expect(bytes[occupiedRow * row + 24 * 4 + 3] == 0)
    }

    @Test func sliderEndpointsAndInsetShareProjection() {
        #expect(StudioPixelTrack.fraction(5, width: 210) == 0)
        #expect(StudioPixelTrack.fraction(105, width: 210) == 0.5)
        #expect(StudioPixelTrack.fraction(205, width: 210) == 1)
        #expect(StudioPixelTrack.fraction(-20, width: 210) == 0)
        #expect(StudioPixelTrack.fraction(400, width: 210) == 1)
    }

    @Test func clickPeaksAreRealAndBounded() {
        #expect(ClickSoundGrid.combed([], buckets: 24).isEmpty)
        #expect(ClickSoundGrid.combed([0, 0], buckets: 2).isEmpty)
        #expect(ClickSoundGrid.combed([0, 0.25, -0.5, 1], buckets: 2) == [0.25, 1])
    }
}


@Suite("BlueSync refined palette")
struct BlueSyncPaletteTests {
    @Test func exactOwnerColorsAndWaveShades() {
        #expect(StudioPixelPalette.ramp(0).body == 0x1D57E6)
        #expect(StudioPixelPalette.ramp(2).body == 0xD64C0C)
        #expect(StudioPixelPalette.ramp(3).body == 0x8925E2)
        #expect(StudioPixelPalette.ramp(4).body == 0x0376B4)
        #expect(StudioPixelPalette.ramp(5).body == 0xB121C1)
        #expect(StudioPixelPalette.waveShade(row: 0, steps: 4, hue: 4) == 0x0369A1)
        #expect(StudioPixelPalette.waveShade(row: 1, steps: 4, hue: 4) == 0x0EA5E9)
        #expect(StudioPixelPalette.waveShade(row: -4, steps: 4, hue: 4) == 0x7DD3FC)
        #expect(StudioPixelPalette.waveShade(row: 3, steps: 4, hue: 4) == 0x7DD3FC)
        #expect(StudioPixelPalette.waveShade(row: -1, steps: 1, hue: 5) == 0xD946EF)
        #expect(StudioPixelPalette.mediaShade(row: 4, rows: 10, hue: 2) == 0xD64C0C)
    }
}
