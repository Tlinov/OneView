import CoreGraphics
@testable import OneView
import Testing

struct ImageRenderPolicyTests {
    @Test func derivesInitialBudgetFromViewportPixels() {
        let budget = ImageRenderPolicy.decodeBudget(
            viewport: CGSize(width: 1512, height: 982),
            backingScale: 2
        )

        #expect(budget == 3072)
    }

    @Test func growsPastLegacyDimensionCapsWithoutExceedingTheMemoryCeiling() {
        let source = ImageSourceGeometry.pixels(CGSize(width: 12000, height: 8000))

        #expect(ImageRenderPolicy.decodeBudget(sourceGeometry: source, magnification: 0.2) == 3072)
        let detail = ImageRenderPolicy.decodeBudget(sourceGeometry: source, magnification: 1)
        #expect(detail > 8192)
        #expect(detail < 12000)
    }

    @Test func memoryBudgetAccountsForAspectRatioInsteadOfClampingTheLongestEdge() {
        let panorama = ImageSourceGeometry.pixels(CGSize(width: 50000, height: 500))

        #expect(ImageRenderPolicy.decodeBudget(
            sourceGeometry: panorama,
            magnification: 1
        ) > 32000)
    }

    @Test func neverRequestsMorePixelsThanTheSourceContains() {
        let budget = ImageRenderPolicy.decodeBudget(
            sourceGeometry: .pixels(CGSize(width: 1800, height: 1200)),
            magnification: 4
        )

        #expect(budget == 1800)
    }

    @Test func resolutionIndependentDocumentsRenderForTheActualZoom() {
        let budget = ImageRenderPolicy.decodeBudget(
            sourceGeometry: .points(CGSize(width: 400, height: 300)),
            magnification: 2,
            backingScale: 1
        )

        #expect(budget == 1024)
    }

    @Test func resolutionIndependentDocumentsIncludeRetinaPixels() {
        let budget = ImageRenderPolicy.decodeBudget(
            sourceGeometry: .points(CGSize(width: 400, height: 300)),
            magnification: 2,
            backingScale: 2
        )

        #expect(budget == 2048)
    }

    @Test func inferredPreviewGeometryCanRequestBeyondTheFirstRaster() {
        let budget = ImageRenderPolicy.decodeBudget(
            sourceGeometry: .inferredPoints(CGSize(width: 2048, height: 1024)),
            magnification: 2,
            backingScale: 1
        )

        #expect(budget == 4096)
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
