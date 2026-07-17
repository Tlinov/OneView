import CoreGraphics
@testable import Imagen
import Testing

struct CanvasGeometryTests {
    @Test func fitDownscalesImagesLargerThanTheViewport() {
        let scale = CanvasGeometry.fittedMagnification(
            sourcePixelSize: CGSize(width: 4000, height: 2000),
            viewport: CGSize(width: 1000, height: 800)
        )
        #expect(scale == 0.25)
    }

    @Test func fitUpscalesSmallImagesToUseTheViewingSurface() {
        let scale = CanvasGeometry.fittedMagnification(
            sourcePixelSize: CGSize(width: 200, height: 100),
            viewport: CGSize(width: 1000, height: 800)
        )
        #expect(scale == 5)
    }
}
