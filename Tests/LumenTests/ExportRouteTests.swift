import Testing
import LumenProject
@testable import LumenExport

@Suite struct ExportRouteTests {
    @Test func missingDerivedStateCannotUseOptimizedRoute() {
        #expect(ExportRenderRoute.select(Timeline(duration: 5)) == .fullRender)
    }
    @Test func gifSettingsRespectBoundsAndAspect() {
        let options = GIFExportOptions(width: 800, fps: 15)
        let size = options.dimensions(aspect: 16.0 / 9)
        #expect(size.0 == 800)
        #expect(abs(Double(size.0) / Double(size.1) - 16.0 / 9) < 0.01)
        #expect(GIFExportOptions(width: 10000, fps: 1000).fps == 30)
        #expect(GIFExportOptions(width: 10000, fps: 1000).dimensions(aspect: 9.0 / 16).1 <= 1600)
    }
}
