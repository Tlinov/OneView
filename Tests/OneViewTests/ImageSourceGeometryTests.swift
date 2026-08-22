import CoreGraphics
@testable import OneView
import Testing

struct ImageSourceGeometryTests {
    @Test func rasterPixelsUseTheDisplayBackingScale() {
        let geometry = ImageSourceGeometry.pixels(CGSize(width: 1200, height: 800))

        #expect(geometry.naturalPointSize(backingScale: 2) == CGSize(width: 600, height: 400))
    }

    @Test func documentPointsKeepTheirNaturalSizeOnRetina() {
        let geometry = ImageSourceGeometry.points(CGSize(width: 595, height: 842))

        #expect(geometry.naturalPointSize(backingScale: 2) == CGSize(width: 595, height: 842))
    }

    @Test func inferredPointsKeepTheRendererOutputSizeOnRetina() {
        let geometry = ImageSourceGeometry.inferredPoints(CGSize(width: 2048, height: 1024))

        #expect(geometry.isResolutionIndependent)
        #expect(geometry.isInferred)
        #expect(geometry.naturalPointSize(backingScale: 2) == CGSize(width: 2048, height: 1024))
    }
}
