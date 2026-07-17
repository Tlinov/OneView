import CoreGraphics
@testable import Imagen
import Testing

struct ViewerWindowSizingPolicyTests {
    private let policy = ViewerWindowSizingPolicy()
    private let availableContentSize = CGSize(width: 1600, height: 1000)
    private let visibleFrame = CGRect(x: 0, y: 25, width: 1600, height: 975)

    @Test func usesNaturalScreenPixelSizeWhenItFits() {
        let contentSize = policy.fittedContentSize(
            imagePixelSize: CGSize(width: 1920, height: 1080),
            backingScale: 2,
            availableContentSize: availableContentSize
        )

        #expect(contentSize == CGSize(width: 960, height: 540))
    }

    @Test func enlargesTinyImagesToAnUsableWindow() {
        let contentSize = policy.fittedContentSize(
            imagePixelSize: CGSize(width: 214, height: 130),
            backingScale: 2,
            availableContentSize: availableContentSize
        )

        #expect(contentSize.width >= 360)
        #expect(contentSize.height >= 240)
        #expect(abs(contentSize.width / contentSize.height - 214.0 / 130.0) < 0.01)
    }

    @Test func constrainsHugeImagesToAllAvailableContentSpace() {
        let contentSize = policy.fittedContentSize(
            imagePixelSize: CGSize(width: 12000, height: 8000),
            backingScale: 2,
            availableContentSize: availableContentSize
        )

        #expect(contentSize.width <= availableContentSize.width)
        #expect(contentSize.height == availableContentSize.height)
        #expect(contentSize.width / contentSize.height == 1.5)
    }

    @Test func preservesExtremeAspectRatiosInsteadOfPaddingThemToTheMinimumViewport() {
        for imageSize in [
            CGSize(width: 2290, height: 120),
            CGSize(width: 120, height: 2290),
        ] {
            let contentSize = policy.fittedContentSize(
                imagePixelSize: imageSize,
                backingScale: 1,
                availableContentSize: availableContentSize
            )

            #expect(contentSize.width <= availableContentSize.width)
            #expect(contentSize.height <= availableContentSize.height)
            #expect(abs(contentSize.width / contentSize.height - imageSize.width / imageSize.height) < 0.02)
        }
    }

    @Test func continuesGrowingTheFreeAxisAfterTheOtherAxisHitsTheScreen() {
        let currentFrame = CGRect(x: 0, y: 175, width: 1600, height: 600)
        let zoomed = policy.zoomedFrame(
            currentFrame: currentFrame,
            fittedFrameSize: CGSize(width: 1280, height: 480),
            visibleFrame: visibleFrame,
            minimumFrameSize: CGSize(width: 580, height: 360),
            magnification: 1.5625
        )

        #expect(zoomed.width == visibleFrame.width)
        #expect(zoomed.height == 750)
        #expect(zoomed.minX == visibleFrame.minX)
    }

    @Test func fillsTheVisibleFrameExactlyWhenBothAxesAreExhausted() {
        let zoomed = policy.zoomedFrame(
            currentFrame: CGRect(x: 100, y: 62.5, width: 1400, height: 900),
            fittedFrameSize: CGSize(width: 1120, height: 720),
            visibleFrame: visibleFrame,
            minimumFrameSize: CGSize(width: 580, height: 360),
            magnification: 1.5625
        )

        #expect(zoomed == visibleFrame)
    }

    @Test func zoomRoundTripReturnsToTheSameFrameWithoutDrift() {
        let initial = CGRect(x: 300, y: 200, width: 800, height: 500)
        let zoomedIn = policy.zoomedFrame(
            currentFrame: initial,
            fittedFrameSize: initial.size,
            visibleFrame: visibleFrame,
            minimumFrameSize: CGSize(width: 580, height: 360),
            magnification: 1.25
        )
        let zoomedOut = policy.zoomedFrame(
            currentFrame: zoomedIn,
            fittedFrameSize: initial.size,
            visibleFrame: visibleFrame,
            minimumFrameSize: CGSize(width: 580, height: 360),
            magnification: 1
        )

        #expect(zoomedOut == initial)
    }

    @Test func growingAnOffsetWindowKeepsItsFrameInsideTheScreen() {
        let zoomed = policy.zoomedFrame(
            currentFrame: CGRect(x: 780, y: 480, width: 800, height: 500),
            fittedFrameSize: CGSize(width: 800, height: 500),
            visibleFrame: visibleFrame,
            minimumFrameSize: CGSize(width: 580, height: 360),
            magnification: 1.25
        )

        #expect(visibleFrame.contains(zoomed))
        #expect(zoomed.maxX == visibleFrame.maxX)
        #expect(zoomed.maxY == visibleFrame.maxY)
    }

    @Test func maximumWindowHasNoSyntheticScreenGap() {
        let zoomed = policy.zoomedFrame(
            currentFrame: visibleFrame,
            fittedFrameSize: CGSize(width: 800, height: 500),
            visibleFrame: visibleFrame,
            minimumFrameSize: CGSize(width: 580, height: 360),
            magnification: 2
        )

        #expect(zoomed.minX == visibleFrame.minX)
        #expect(zoomed.minY == visibleFrame.minY)
        #expect(zoomed.maxX == visibleFrame.maxX)
        #expect(zoomed.maxY == visibleFrame.maxY)
    }

    @Test func shrinkingAFullScreenPortraitRestoresItsWindowShape() {
        let fittedFrameSize = CGSize(width: 600, height: 900)
        let zoomed = policy.zoomedFrame(
            currentFrame: visibleFrame,
            fittedFrameSize: fittedFrameSize,
            visibleFrame: visibleFrame,
            minimumFrameSize: CGSize(width: 580, height: 360),
            magnification: 2
        )

        #expect(zoomed.width == 1200)
        #expect(zoomed.height == visibleFrame.height)

        let restored = policy.zoomedFrame(
            currentFrame: zoomed,
            fittedFrameSize: fittedFrameSize,
            visibleFrame: visibleFrame,
            minimumFrameSize: CGSize(width: 580, height: 360),
            magnification: 1
        )

        #expect(restored.size == fittedFrameSize)
        #expect(restored.width / restored.height == fittedFrameSize.width / fittedFrameSize.height)
    }

    @Test func minimumWindowKeepsTheFittedShapeInsteadOfCollapsingOneAxis() {
        let fittedFrameSize = CGSize(width: 600, height: 900)
        let zoomed = policy.zoomedFrame(
            currentFrame: CGRect(origin: .zero, size: fittedFrameSize),
            fittedFrameSize: fittedFrameSize,
            visibleFrame: visibleFrame,
            minimumFrameSize: CGSize(width: 360, height: 240),
            magnification: 0.1
        )

        #expect(zoomed.size == CGSize(width: 360, height: 540))
        #expect(zoomed.width / zoomed.height == fittedFrameSize.width / fittedFrameSize.height)
    }
}
