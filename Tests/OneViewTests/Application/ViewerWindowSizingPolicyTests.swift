import CoreGraphics
@testable import OneView
@testable import OneViewApplication
import Testing

struct ViewerWindowSizingPolicyTests {
    private let policy = ViewerWindowSizingPolicy()
    private let availableContentSize = CGSize(width: 1600, height: 1000)
    private let visibleFrame = CGRect(x: 0, y: 25, width: 1600, height: 975)

    @Test func usesNaturalScreenPixelSizeWhenItFits() {
        let contentSize = policy.fittedContentSize(
            imagePointSize: CGSize(width: 960, height: 540),
            availableContentSize: availableContentSize
        )

        #expect(contentSize == CGSize(width: 960, height: 540))
    }

    @Test func enlargesTinyImagesToAnUsableWindow() {
        let contentSize = policy.fittedContentSize(
            imagePointSize: CGSize(width: 107, height: 65),
            availableContentSize: availableContentSize
        )

        #expect(contentSize.width >= 360)
        #expect(contentSize.height >= 240)
        #expect(abs(contentSize.width / contentSize.height - 214.0 / 130.0) < 0.01)
    }

    @Test func constrainsHugeImagesToAllAvailableContentSpace() {
        let contentSize = policy.fittedContentSize(
            imagePointSize: CGSize(width: 6000, height: 4000),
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
                imagePointSize: imageSize,
                availableContentSize: availableContentSize
            )

            #expect(contentSize.width <= availableContentSize.width)
            #expect(contentSize.height <= availableContentSize.height)
            #expect(abs(contentSize.width / contentSize.height - imageSize.width / imageSize.height) < 0.02)
        }
    }

    @Test func textDocumentsOpenAsAPortraitA4Page() {
        let contentSize = policy.fittedTextDocumentContentSize(
            availableContentSize: availableContentSize
        )

        #expect(contentSize.height == 960)
        #expect(abs(contentSize.width / contentSize.height - 210.0 / 297.0) < 0.0001)
        #expect(contentSize.width < contentSize.height)
    }

    @Test func textDocumentA4ProportionSurvivesEitherScreenConstraint() {
        for availableSize in [
            CGSize(width: 500, height: 600),
            CGSize(width: 400, height: 1000),
        ] {
            let contentSize = policy.fittedTextDocumentContentSize(
                availableContentSize: availableSize
            )

            #expect(contentSize.width <= availableSize.width)
            #expect(contentSize.height <= availableSize.height)
            #expect(abs(contentSize.width / contentSize.height - 210.0 / 297.0) < 0.0001)
        }
    }

    @Test func containedMaximumStopsBeforeEitherAxisWouldDistortTheFittedShape() {
        let magnification = policy.maximumContainedMagnification(
            fittedFrameSize: CGSize(width: 700, height: 1000),
            maximumFrameSize: CGSize(width: 1600, height: 1200)
        )

        #expect(magnification == 1.2)
    }

    @Test func continuesGrowingTheFreeAxisAfterTheOtherAxisHitsTheScreen() {
        let currentFrame = CGRect(x: 0, y: 175, width: 1600, height: 600)
        let zoomed = policy.zoomedFrame(
            around: CGPoint(x: currentFrame.midX, y: currentFrame.midY),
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
            around: CGPoint(x: 800, y: 512.5),
            fittedFrameSize: CGSize(width: 1120, height: 720),
            visibleFrame: visibleFrame,
            minimumFrameSize: CGSize(width: 580, height: 360),
            magnification: 1.5625
        )

        #expect(zoomed == visibleFrame)
    }

    @Test func zoomRoundTripReturnsToTheSameFrameWithoutDrift() {
        let initial = CGRect(x: 300, y: 200, width: 800, height: 500)
        let anchor = CGPoint(x: initial.midX, y: initial.midY)
        let zoomedIn = policy.zoomedFrame(
            around: anchor,
            fittedFrameSize: initial.size,
            visibleFrame: visibleFrame,
            minimumFrameSize: CGSize(width: 580, height: 360),
            magnification: 1.25
        )
        let zoomedOut = policy.zoomedFrame(
            around: anchor,
            fittedFrameSize: initial.size,
            visibleFrame: visibleFrame,
            minimumFrameSize: CGSize(width: 580, height: 360),
            magnification: 1
        )

        #expect(zoomedIn != initial)
        #expect(zoomedOut == initial)
    }

    @Test func textWindowGrowthKeepsTheSafeViewportAnchorAtItsScreenPoint() {
        let viewportAnchor = CGPoint(x: 0.23, y: 0.71)
        let insets = TextDocumentViewportInsets(top: 32, left: 0, bottom: 0, right: 0)
        let initialFrame = CGRect(x: 500, y: 390, width: 600, height: 600)
        let screenAnchor = CGPoint(
            x: initialFrame.minX + insets.left
                + viewportAnchor.x * (initialFrame.width - insets.left - insets.right),
            y: initialFrame.maxY - insets.top
                - viewportAnchor.y * (initialFrame.height - insets.top - insets.bottom)
        )
        let frame = policy.zoomedFrame(
            for: TextDocumentWindowScaleRequest(
                magnification: 1.25,
                viewportAnchor: viewportAnchor,
                screenAnchor: screenAnchor,
                viewportInsets: insets
            ),
            fittedFrameSize: initialFrame.size,
            visibleFrame: visibleFrame,
            minimumFrameSize: CGSize(width: 580, height: 360)
        )
        let viewportWidth = frame.width - insets.left - insets.right
        let viewportHeight = frame.height - insets.top - insets.bottom
        let resolvedScreenPoint = CGPoint(
            x: frame.minX + insets.left + viewportAnchor.x * viewportWidth,
            y: frame.maxY - insets.top - viewportAnchor.y * viewportHeight
        )

        #expect(abs(resolvedScreenPoint.x - screenAnchor.x) < 0.000_001)
        #expect(abs(resolvedScreenPoint.y - screenAnchor.y) < 0.000_001)
        #expect(frame.maxY == visibleFrame.maxY)
        #expect(frame.height > initialFrame.height)
        #expect(frame.height < initialFrame.height * 1.25)
    }

    @Test func growingAnOffsetWindowKeepsItsFrameInsideTheScreen() {
        let zoomed = policy.zoomedFrame(
            around: CGPoint(x: 1180, y: 730),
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
            around: CGPoint(x: visibleFrame.midX, y: visibleFrame.midY),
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
        let anchor = CGPoint(x: visibleFrame.midX, y: visibleFrame.midY)
        let zoomed = policy.zoomedFrame(
            around: anchor,
            fittedFrameSize: fittedFrameSize,
            visibleFrame: visibleFrame,
            minimumFrameSize: CGSize(width: 580, height: 360),
            magnification: 2
        )

        #expect(zoomed.width == 1200)
        #expect(zoomed.height == visibleFrame.height)

        let restored = policy.zoomedFrame(
            around: anchor,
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
            around: CGPoint(x: fittedFrameSize.width / 2, y: fittedFrameSize.height / 2),
            fittedFrameSize: fittedFrameSize,
            visibleFrame: visibleFrame,
            minimumFrameSize: CGSize(width: 360, height: 240),
            magnification: 0.1
        )

        #expect(zoomed.size == CGSize(width: 360, height: 540))
        #expect(zoomed.width / zoomed.height == fittedFrameSize.width / fittedFrameSize.height)
    }
}
