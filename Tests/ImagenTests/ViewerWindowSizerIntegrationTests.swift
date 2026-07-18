import AppKit
@testable import Imagen
import Testing

struct ViewerWindowSizerIntegrationTests {
    @MainActor
    @Test func emptyViewerHasAnIntentionalCompactSize() {
        let window = makeWindow()
        let sizer = ViewerWindowSizer()
        let display = ViewerDisplayContext(
            visibleFrame: CGRect(x: 0, y: 25, width: 1600, height: 1000),
            backingScale: 2
        )

        sizer.fitEmpty(window: window, display: display)

        #expect(
            window.contentRect(forFrameRect: window.frame).size
                == ViewerWindowSizer.emptyContentSize
        )
        #expect(window.contentMinSize == ViewerWindowSizer.emptyContentSize)
        #expect(display.visibleFrame.contains(window.frame))
    }

    @MainActor
    @Test func mediaFitReplacesTheEmptyViewerMinimum() {
        let window = makeWindow()
        let sizer = ViewerWindowSizer()
        let display = ViewerDisplayContext(
            visibleFrame: CGRect(x: 0, y: 25, width: 1600, height: 1000),
            backingScale: 1
        )

        sizer.fitEmpty(window: window, display: display)
        sizer.fit(
            window: window,
            presentationID: .asset(URL(fileURLWithPath: "/tmp/wide.png")),
            sourceGeometry: .pixels(CGSize(width: 1200, height: 400)),
            display: display
        )

        #expect(window.contentMinSize == ViewerWindowSizingPolicy.minimumViewport)
        #expect(display.visibleFrame.contains(window.frame))
    }

    @MainActor
    @Test func fitsARealWindowAgainstOneAndTwoXDisplays() {
        let window = makeWindow()
        let sizer = ViewerWindowSizer()
        let retinaDisplay = ViewerDisplayContext(
            visibleFrame: CGRect(x: 0, y: 25, width: 1600, height: 975),
            backingScale: 2
        )

        sizer.fit(
            window: window,
            presentationID: .asset(URL(fileURLWithPath: "/tmp/image.tiff")),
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
            presentationID: .asset(URL(fileURLWithPath: "/tmp/image.tiff")),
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
        let sizer = ViewerWindowSizer()
        let display = ViewerDisplayContext(
            visibleFrame: CGRect(x: 0, y: 25, width: 1600, height: 1000),
            backingScale: 2
        )
        let pageSize = CGSize(width: 595, height: 842)

        sizer.fit(
            window: window,
            presentationID: .page(assetID: URL(fileURLWithPath: "/tmp/document.pdf"), index: 0),
            sourceGeometry: .points(pageSize),
            display: display
        )

        #expect(window.contentRect(forFrameRect: window.frame).size == pageSize)
        #expect(display.visibleFrame.contains(window.frame))
    }
}

extension ViewerWindowSizerIntegrationTests {
    @MainActor
    @Test func zoomFillsTheSyntheticDisplayUsingARealWindow() {
        let window = makeWindow()
        let sizer = ViewerWindowSizer()
        let display = ViewerDisplayContext(
            visibleFrame: CGRect(x: 0, y: 25, width: 1600, height: 1000),
            backingScale: 1
        )
        sizer.fit(
            window: window,
            presentationID: .asset(URL(fileURLWithPath: "/tmp/image.png")),
            sourceGeometry: .pixels(CGSize(width: 800, height: 500)),
            display: display
        )

        #expect(sizer.zoom(window: window, factor: 2, display: display) != nil)
        #expect(window.frame == display.visibleFrame)
    }

    @MainActor
    @Test func fullScreenLeavesWindowSizingToAppKitSoCanvasZoomCanTakeOver() {
        let window = FullScreenTestWindow(
            contentRect: CGRect(x: 200, y: 200, width: 800, height: 500),
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        let sizer = ViewerWindowSizer()
        let display = ViewerDisplayContext(
            visibleFrame: CGRect(x: 0, y: 25, width: 1600, height: 1000),
            backingScale: 1
        )
        sizer.fit(
            window: window,
            presentationID: .asset(URL(fileURLWithPath: "/tmp/fullscreen.png")),
            sourceGeometry: .pixels(CGSize(width: 800, height: 500)),
            display: display
        )
        let frame = window.frame

        #expect(sizer.zoom(window: window, factor: 1.25, display: display) == nil)
        #expect(window.frame == frame)
    }

    @MainActor
    @Test func zoomOutLeavesTheScreenBoundaryWithoutLatentWindowScale() {
        let window = makeWindow()
        let sizer = ViewerWindowSizer()
        let display = ViewerDisplayContext(
            visibleFrame: CGRect(x: 0, y: 25, width: 1600, height: 1000),
            backingScale: 1
        )
        sizer.fit(
            window: window,
            presentationID: .asset(URL(fileURLWithPath: "/tmp/image.png")),
            sourceGeometry: .pixels(CGSize(width: 800, height: 500)),
            display: display
        )

        #expect(sizer.zoom(window: window, factor: 10, display: display) != nil)
        #expect(window.frame == display.visibleFrame)
        #expect(sizer.zoom(window: window, factor: 0.8, display: display) != nil)
        #expect(window.frame.width < display.visibleFrame.width)
        #expect(window.frame.height < display.visibleFrame.height)
    }

    @MainActor
    @Test func oneZoomGestureScalesTheCanvasWhileWindowMeetsTheBoundary() {
        let window = makeWindow()
        let scrollView = ImageCanvasScrollView(frame: window.contentView?.bounds ?? .zero)
        let imageSize = CGSize(width: 595, height: 842)
        scrollView.documentView = NSView(frame: CGRect(origin: .zero, size: imageSize))
        scrollView.imagePointSize = imageSize
        window.contentView = scrollView

        let sizer = ViewerWindowSizer()
        let display = ViewerDisplayContext(
            visibleFrame: CGRect(x: 0, y: 25, width: 1600, height: 1000),
            backingScale: 1
        )
        sizer.fit(
            window: window,
            presentationID: .asset(URL(fileURLWithPath: "/tmp/image.png")),
            sourceGeometry: .pixels(imageSize),
            display: display
        )
        scrollView.layoutSubtreeIfNeeded()
        scrollView.fitImage()

        let initialFrame = window.frame
        let initialMagnification = scrollView.magnification
        var magnificationWhenWindowResizes: CGFloat?
        scrollView.resizeWindow = { factor in
            magnificationWhenWindowResizes = scrollView.magnification
            return sizer.zoom(window: window, factor: factor, display: display)
        }

        scrollView.zoom(by: 1.25)
        scrollView.layoutSubtreeIfNeeded()

        #expect(window.frame.width > initialFrame.width)
        #expect(window.frame.height == display.visibleFrame.height)
        #expect(abs((magnificationWhenWindowResizes ?? 0) - initialMagnification) < 0.001)
        #expect(abs(scrollView.magnification - initialMagnification * 1.25) < 0.001)
        #expect(scrollView.allowsScrollPanning)
    }

    @MainActor
    @Test func refitsARealWindowWhenNavigationChangesTheImageShape() {
        let window = makeWindow()
        let sizer = ViewerWindowSizer()
        let display = ViewerDisplayContext(
            visibleFrame: CGRect(x: 0, y: 25, width: 1600, height: 1000),
            backingScale: 1
        )

        sizer.fit(
            window: window,
            presentationID: .asset(URL(fileURLWithPath: "/tmp/landscape.png")),
            sourceGeometry: .pixels(CGSize(width: 1200, height: 800)),
            display: display
        )
        sizer.fit(
            window: window,
            presentationID: .asset(URL(fileURLWithPath: "/tmp/wide.png")),
            sourceGeometry: .pixels(CGSize(width: 2290, height: 120)),
            display: display
        )

        let contentSize = window.contentRect(forFrameRect: window.frame).size
        #expect(abs(contentSize.width / contentSize.height - 2290.0 / 120.0) < 0.05)
        #expect(contentSize.width == display.visibleFrame.width)
        #expect(contentSize.height < ViewerWindowSizingPolicy.minimumViewport.height)
    }

    @MainActor
    @Test func documentPageIdentityRestoresTheWindowWithoutResettingRefinement() {
        let window = makeWindow()
        let sizer = ViewerWindowSizer()
        let display = ViewerDisplayContext(
            visibleFrame: CGRect(x: 0, y: 25, width: 1600, height: 1000),
            backingScale: 1
        )
        let assetID = URL(fileURLWithPath: "/tmp/document.pdf")
        let pageSize = CGSize(width: 595, height: 842)

        sizer.fit(
            window: window,
            presentationID: .page(assetID: assetID, index: 0),
            sourceGeometry: .points(pageSize),
            display: display
        )
        let fittedFrame = window.frame

        #expect(sizer.zoom(window: window, factor: 2, display: display) != nil)
        let zoomedFrame = window.frame
        #expect(zoomedFrame != fittedFrame)

        sizer.fit(
            window: window,
            presentationID: .page(assetID: assetID, index: 0),
            sourceGeometry: .points(pageSize),
            display: display
        )
        #expect(window.frame == zoomedFrame)

        sizer.fit(
            window: window,
            presentationID: .page(assetID: assetID, index: 1),
            sourceGeometry: .points(pageSize),
            display: display
        )

        #expect(window.frame.size == fittedFrame.size)
        #expect(display.visibleFrame.contains(window.frame))
    }

    @MainActor
    @Test func textDocumentsRestoreAComfortableCanvasAfterTinyMedia() {
        let window = makeWindow()
        let sizer = ViewerWindowSizer()
        let display = ViewerDisplayContext(
            visibleFrame: CGRect(x: 0, y: 25, width: 1600, height: 1000),
            backingScale: 2
        )
        sizer.fit(
            window: window,
            presentationID: .asset(URL(fileURLWithPath: "/tmp/extreme.png")),
            sourceGeometry: .pixels(CGSize(width: 100, height: 2000)),
            display: display
        )
        sizer.fitTextDocument(
            window: window,
            assetID: URL(fileURLWithPath: "/tmp/readme.md"),
            display: display
        )

        let contentSize = window.contentRect(forFrameRect: window.frame).size
        #expect(contentSize == CGSize(width: 960, height: 760))
        #expect(window.contentMinSize == CGSize(width: 520, height: 360))
        #expect(display.visibleFrame.contains(window.frame))
    }

    @MainActor
    private func makeWindow() -> NSWindow {
        NSWindow(
            contentRect: CGRect(x: 200, y: 200, width: 800, height: 500),
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
    }
}

@MainActor
private final class FullScreenTestWindow: NSWindow {
    override var styleMask: NSWindow.StyleMask {
        get { super.styleMask.union(.fullScreen) }
        set { super.styleMask = newValue.subtracting(.fullScreen) }
    }
}

private extension ViewerWindowSizerIntegrationTests {
    @MainActor
    @Test func zoomAfterManualResizeScalesFromTheActualWindowFrame() {
        let window = makeWindow()
        let sizer = ViewerWindowSizer()
        let display = ViewerDisplayContext(
            visibleFrame: CGRect(x: 0, y: 25, width: 2400, height: 1800),
            backingScale: 1
        )
        sizer.fit(
            window: window,
            presentationID: .asset(URL(fileURLWithPath: "/tmp/manual-resize.png")),
            sourceGeometry: .pixels(CGSize(width: 800, height: 500)),
            display: display
        )

        let fittedContent = window.contentRect(forFrameRect: window.frame).size
        let manuallyResizedContent = CGSize(
            width: fittedContent.width * 1.5,
            height: fittedContent.height * 1.5
        )
        let manuallyResizedFrameSize = window.frameRect(
            forContentRect: CGRect(origin: .zero, size: manuallyResizedContent)
        ).size
        window.setFrame(
            CGRect(origin: window.frame.origin, size: manuallyResizedFrameSize),
            display: false
        )

        #expect(sizer.zoom(window: window, factor: 1.25, display: display) != nil)

        #expect(abs(window.frame.width - manuallyResizedFrameSize.width * 1.25) < 1)
        #expect(abs(window.frame.height - manuallyResizedFrameSize.height * 1.25) < 1)
    }

    @MainActor
    @Test func backingScaleTransitionRefitsPixelNaturalSizeBeforeNextZoom() {
        let window = makeWindow()
        let sizer = ViewerWindowSizer()
        let retinaDisplay = ViewerDisplayContext(
            visibleFrame: CGRect(x: 0, y: 25, width: 3200, height: 2200),
            backingScale: 2
        )
        let standardDisplay = ViewerDisplayContext(
            visibleFrame: retinaDisplay.visibleFrame,
            backingScale: 1
        )
        let sourceGeometry = ImageSourceGeometry.pixels(CGSize(width: 2400, height: 1200))
        let presentationID = MediaPresentationID.asset(URL(fileURLWithPath: "/tmp/backing.png"))

        sizer.fit(
            window: window,
            presentationID: presentationID,
            sourceGeometry: sourceGeometry,
            display: retinaDisplay
        )
        #expect(window.contentRect(forFrameRect: window.frame).size == CGSize(width: 1200, height: 600))
        #expect(sizer.zoom(window: window, factor: 1.25, display: retinaDisplay) != nil)

        sizer.fit(
            window: window,
            presentationID: presentationID,
            sourceGeometry: sourceGeometry,
            display: standardDisplay
        )
        #expect(window.contentRect(forFrameRect: window.frame).size == CGSize(width: 2400, height: 1200))

        #expect(sizer.zoom(window: window, factor: 1.25, display: standardDisplay) != nil)
        #expect(window.contentRect(forFrameRect: window.frame).size == CGSize(width: 3000, height: 1500))
    }
}
