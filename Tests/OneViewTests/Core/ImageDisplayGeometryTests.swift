import CoreGraphics
@testable import OneView
import Testing

struct ImageDisplayGeometryTests {
    @Test func fitDownscalesImagesLargerThanTheViewport() {
        let scale = ImageDisplayGeometry.fittedMagnification(
            imageSize: CGSize(width: 4000, height: 2000),
            viewport: CGSize(width: 1000, height: 800)
        )
        #expect(scale == 0.25)
    }

    @Test func fitUpscalesSmallImagesToUseTheViewingSurface() {
        let scale = ImageDisplayGeometry.fittedMagnification(
            imageSize: CGSize(width: 200, height: 100),
            viewport: CGSize(width: 1000, height: 800)
        )
        #expect(scale == 5)
    }

    @Test func coverFillsBothAxesWhenTheViewportShapeDiffers() {
        let scale = ImageDisplayGeometry.coveringMagnification(
            imageSize: CGSize(width: 595, height: 842),
            viewport: CGSize(width: 744, height: 1000)
        )

        #expect(abs(scale - 744.0 / 595.0) < 0.001)
        #expect(842 * scale >= 1000)
    }

    @Test func pixelAlignedFitCoversOnlyARoundingMismatch() {
        let imageSize = CGSize(width: 297.5, height: 421)
        let viewport = CGSize(width: 360, height: 510)
        let scale = ImageDisplayGeometry.pixelAlignedFittedMagnification(
            imageSize: imageSize,
            viewport: viewport,
            backingScale: 2
        )

        #expect(scale == ImageDisplayGeometry.coveringMagnification(
            imageSize: imageSize,
            viewport: viewport
        ))
    }

    @Test func pixelAlignedFitKeepsMeaningfulLetterboxing() {
        let imageSize = CGSize(width: 600, height: 400)
        let viewport = CGSize(width: 500, height: 500)
        let scale = ImageDisplayGeometry.pixelAlignedFittedMagnification(
            imageSize: imageSize,
            viewport: viewport,
            backingScale: 2
        )

        #expect(scale == ImageDisplayGeometry.fittedMagnification(
            imageSize: imageSize,
            viewport: viewport
        ))
    }
}
