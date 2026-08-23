import AppKit
@testable import OneView
@testable import OneViewApplication
import Testing

struct ViewerGeometryControllerTests {
    @MainActor
    @Test func emptyViewerHasAnIntentionalCompactSize() {
        let window = makeWindow()
        let sizer = ViewerPresentationGeometryController()
        let display = ViewerDisplayContext(
            visibleFrame: CGRect(x: 0, y: 25, width: 1600, height: 1000),
            backingScale: 2
        )

        sizer.fitEmpty(window: window, display: display)

        #expect(
            window.contentRect(forFrameRect: window.frame).size
                == ViewerPresentationGeometryController.emptyContentSize
        )
        #expect(window.contentMinSize == ViewerPresentationGeometryController.emptyContentSize)
        #expect(display.visibleFrame.contains(window.frame))
    }

    @MainActor
    @Test func mediaFitReplacesTheEmptyViewerMinimum() {
        let window = makeWindow()
        let sizer = ViewerPresentationGeometryController()
        let display = ViewerDisplayContext(
            visibleFrame: CGRect(x: 0, y: 25, width: 1600, height: 1000),
            backingScale: 1
        )

        sizer.fitEmpty(window: window, display: display)
        sizer.fit(
            window: window,
            assetID: URL(fileURLWithPath: "/tmp/wide.png"),
            sourceGeometry: .pixels(CGSize(width: 1200, height: 400)),
            display: display
        )

        #expect(window.contentMinSize == ViewerWindowSizingPolicy.minimumViewport)
        #expect(display.visibleFrame.contains(window.frame))
    }

    @MainActor
    @Test func fitsARealWindowAgainstOneAndTwoXDisplays() {
        let window = makeWindow()
        let sizer = ViewerPresentationGeometryController()
        let retinaDisplay = ViewerDisplayContext(
            visibleFrame: CGRect(x: 0, y: 25, width: 1600, height: 975),
            backingScale: 2
        )

        sizer.fit(
            window: window,
            assetID: URL(fileURLWithPath: "/tmp/image.tiff"),
            sourceGeometry: .pixels(CGSize(width: 1920, height: 1080)),
            display: retinaDisplay
        )

        let retinaContentSize = window.contentRect(forFrameRect: window.frame).size
        #expect(retinaContentSize == CGSize(width: 960, height: 540))
        #expect(retinaDisplay.visibleFrame.contains(window.frame))

        let standardDisplay = ViewerDisplayContext(
            visibleFrame: CGRect(x: 1600, y: 0, width: 1024, height: 768),
            backingScale: 1
        )
        sizer.fit(
            window: window,
            assetID: URL(fileURLWithPath: "/tmp/image.tiff"),
            sourceGeometry: .pixels(CGSize(width: 1920, height: 1080)),
            display: standardDisplay
        )

        #expect(standardDisplay.visibleFrame.contains(window.frame))
        #expect(window.frame.width > retinaContentSize.width)
        #expect(abs(window.frame.width / window.frame.height - 16.0 / 9.0) < 0.01)
    }

    @MainActor
    @Test func resolutionIndependentPageKeepsAnAdequatePointSizeOnRetina() {
        let window = makeWindow()
        let sizer = ViewerPresentationGeometryController()
        let display = ViewerDisplayContext(
            visibleFrame: CGRect(x: 0, y: 25, width: 1600, height: 1000),
            backingScale: 2
        )
        let pageSize = CGSize(width: 595, height: 842)

        sizer.fit(
            window: window,
            assetID: URL(fileURLWithPath: "/tmp/document.pdf"),
            sourceGeometry: .points(pageSize),
            display: display
        )

        #expect(window.contentRect(forFrameRect: window.frame).size == pageSize)
        #expect(display.visibleFrame.contains(window.frame))
    }
}
