import CoreGraphics
@testable import Imagen
import Testing

struct ViewerWindowSizingPolicyTests {
    private let policy = ViewerWindowSizingPolicy()
    private let screen = CGSize(width: 1600, height: 1000)

    @Test func usesNaturalScreenPixelSizeWhenItFits() {
        let layout = policy.layout(
            imagePixelSize: CGSize(width: 1920, height: 1080),
            backingScale: 2,
            visibleScreenSize: screen
        )

        #expect(layout.imageViewportSize == CGSize(width: 960, height: 540))
        #expect(layout.contentSize == CGSize(width: 960, height: 648))
    }

    @Test func enlargesTinyImagesToAnUsableWindow() {
        let layout = policy.layout(
            imagePixelSize: CGSize(width: 214, height: 130),
            backingScale: 2,
            visibleScreenSize: screen
        )

        #expect(layout.imageViewportSize.width >= 580)
        #expect(layout.imageViewportSize.height >= 320)
        #expect(abs(layout.imageViewportSize.width / layout.imageViewportSize.height - 214.0 / 130.0) < 0.01)
    }

    @Test func constrainsHugeImagesToTheVisibleScreen() {
        let layout = policy.layout(
            imagePixelSize: CGSize(width: 12000, height: 8000),
            backingScale: 2,
            visibleScreenSize: screen
        )

        #expect(layout.contentSize.width <= screen.width - 96)
        #expect(layout.contentSize.height <= screen.height - 96)
        #expect(layout.imageViewportSize.width / layout.imageViewportSize.height == 1.5)
    }
}
