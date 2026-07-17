import CoreGraphics
@testable import Imagen
import Testing

struct ViewerWindowSizingPolicyTests {
    private let policy = ViewerWindowSizingPolicy()
    private let availableContentSize = CGSize(width: 1600, height: 1000)
    private let visibleFrame = CGRect(x: 0, y: 25, width: 1600, height: 975)

    @Test func usesNaturalScreenPixelSizeWhenItFits() {
        let layout = policy.layout(
            imagePixelSize: CGSize(width: 1920, height: 1080),
            backingScale: 2,
            availableContentSize: availableContentSize
        )

        #expect(layout.imageViewportSize == CGSize(width: 960, height: 540))
        #expect(layout.contentSize == CGSize(width: 960, height: 648))
    }

    @Test func enlargesTinyImagesToAnUsableWindow() {
        let layout = policy.layout(
            imagePixelSize: CGSize(width: 214, height: 130),
            backingScale: 2,
            availableContentSize: availableContentSize
        )

        #expect(layout.imageViewportSize.width >= 580)
        #expect(layout.imageViewportSize.height >= 320)
        #expect(abs(layout.imageViewportSize.width / layout.imageViewportSize.height - 214.0 / 130.0) < 0.01)
    }

    @Test func constrainsHugeImagesToAllAvailableContentSpace() {
        let layout = policy.layout(
            imagePixelSize: CGSize(width: 12000, height: 8000),
            backingScale: 2,
            availableContentSize: availableContentSize
        )

        #expect(layout.contentSize.width <= availableContentSize.width)
        #expect(layout.contentSize.height == availableContentSize.height)
        #expect(layout.imageViewportSize.width / layout.imageViewportSize.height == 1.5)
    }

    @Test func continuesGrowingTheFreeAxisAfterTheOtherAxisHitsTheScreen() {
        let currentFrame = CGRect(x: 0, y: 175, width: 1600, height: 600)
        let zoomed = policy.zoomedFrame(
            currentFrame: currentFrame,
            visibleFrame: visibleFrame,
            minimumFrameSize: CGSize(width: 580, height: 360),
            factor: 1.25
        )

        #expect(zoomed.width == visibleFrame.width)
        #expect(zoomed.height == 750)
        #expect(zoomed.minX == visibleFrame.minX)
    }

    @Test func fillsTheVisibleFrameExactlyWhenBothAxesAreExhausted() {
        let zoomed = policy.zoomedFrame(
            currentFrame: CGRect(x: 100, y: 62.5, width: 1400, height: 900),
            visibleFrame: visibleFrame,
            minimumFrameSize: CGSize(width: 580, height: 360),
            factor: 1.25
        )

        #expect(zoomed == visibleFrame)
    }

    @Test func zoomRoundTripReturnsToTheSameFrameWithoutDrift() {
        let initial = CGRect(x: 300, y: 200, width: 800, height: 500)
        let zoomedIn = policy.zoomedFrame(
            currentFrame: initial,
            visibleFrame: visibleFrame,
            minimumFrameSize: CGSize(width: 580, height: 360),
            factor: 1.25
        )
        let zoomedOut = policy.zoomedFrame(
            currentFrame: zoomedIn,
            visibleFrame: visibleFrame,
            minimumFrameSize: CGSize(width: 580, height: 360),
            factor: 0.8
        )

        #expect(zoomedOut == initial)
    }

    @Test func growingAnOffsetWindowKeepsItsFrameInsideTheScreen() {
        let zoomed = policy.zoomedFrame(
            currentFrame: CGRect(x: 780, y: 480, width: 800, height: 500),
            visibleFrame: visibleFrame,
            minimumFrameSize: CGSize(width: 580, height: 360),
            factor: 1.25
        )

        #expect(visibleFrame.contains(zoomed))
        #expect(zoomed.maxX == visibleFrame.maxX)
        #expect(zoomed.maxY == visibleFrame.maxY)
    }

    @Test func maximumWindowHasNoSyntheticScreenGap() {
        let zoomed = policy.zoomedFrame(
            currentFrame: visibleFrame,
            visibleFrame: visibleFrame,
            minimumFrameSize: CGSize(width: 580, height: 360),
            factor: 1.25
        )

        #expect(zoomed.minX == visibleFrame.minX)
        #expect(zoomed.minY == visibleFrame.minY)
        #expect(zoomed.maxX == visibleFrame.maxX)
        #expect(zoomed.maxY == visibleFrame.maxY)
    }
}
