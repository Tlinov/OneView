import CoreGraphics
@testable import Imagen
import Testing

struct ImageRenderPolicyTests {
    @Test func derivesInitialBudgetFromViewportPixels() {
        let budget = ImageRenderPolicy.decodeBudget(
            viewport: CGSize(width: 1512, height: 982),
            backingScale: 2
        )

        #expect(budget == 3072)
    }

    @Test func growsWithCanvasMagnificationWithoutExceedingTheMemoryCeiling() {
        let source = CGSize(width: 12000, height: 8000)

        #expect(ImageRenderPolicy.decodeBudget(sourcePixelSize: source, magnification: 0.2) == 3072)
        #expect(ImageRenderPolicy.decodeBudget(sourcePixelSize: source, magnification: 1) == 8192)
    }

    @Test func neverRequestsMorePixelsThanTheSourceContains() {
        let budget = ImageRenderPolicy.decodeBudget(
            sourcePixelSize: CGSize(width: 1800, height: 1200),
            magnification: 4
        )

        #expect(budget == 1800)
    }

    @Test func resolutionIndependentDocumentsRenderForTheActualZoom() {
        let budget = ImageRenderPolicy.decodeBudget(
            sourcePixelSize: CGSize(width: 400, height: 300),
            magnification: 2,
            isResolutionIndependent: true
        )

        #expect(budget == 1024)
    }

    @Test func leavesSmallImagesAtNativeResolution() {
        let result = ImageRenderPolicy.constrainedSize(
            source: CGSize(width: 1200, height: 800),
            maxPixelSize: 2048
        )
        #expect(result == CGSize(width: 1200, height: 800))
    }

    @Test func downsamplesHugeImagesWithoutChangingAspectRatio() {
        let result = ImageRenderPolicy.constrainedSize(
            source: CGSize(width: 24000, height: 12000),
            maxPixelSize: 6000
        )
        #expect(result == CGSize(width: 6000, height: 3000))
    }
}
