import CoreGraphics
@testable import Imagen
import Testing

struct RenderPolicyTests {
    @Test func leavesSmallImagesAtNativeResolution() {
        let result = RenderPolicy.constrainedSize(
            source: CGSize(width: 1200, height: 800),
            maxPixelSize: 2048
        )
        #expect(result == CGSize(width: 1200, height: 800))
    }

    @Test func downsamplesHugeImagesWithoutChangingAspectRatio() {
        let result = RenderPolicy.constrainedSize(
            source: CGSize(width: 24000, height: 12000),
            maxPixelSize: 6000
        )
        #expect(result == CGSize(width: 6000, height: 3000))
    }
}
