import AppKit
@testable import OneView
@testable import OneViewApplication
import Testing

@MainActor
final class FullScreenTestWindow: NSWindow {
    override var styleMask: NSWindow.StyleMask {
        get { super.styleMask.union(.fullScreen) }
        set { super.styleMask = newValue.subtracting(.fullScreen) }
    }
}

extension ViewerGeometryControllerTests {
    @MainActor
    @Test func disabledRefitKeepsTheWindowAndMakesItTheNextZoomBaseline() {
        let window = makeWindow()
        let preferences = OneViewPreferences()
        preferences.windowBrowsingBehavior = .keepSize
        let sizer = ViewerPresentationGeometryController(preferences: preferences)
        let display = ViewerDisplayContext(
            visibleFrame: CGRect(x: 0, y: 25, width: 2400, height: 1800),
            backingScale: 1
        )
        let browsingSessionID = UUID()
        sizer.fit(
            window: window,
            assetID: URL(fileURLWithPath: "/tmp/first.png"),
            browsingSessionID: browsingSessionID,
            sourceGeometry: .pixels(CGSize(width: 800, height: 500)),
            display: display
        )
        let preservedFrame = CGRect(x: 320, y: 280, width: 1100, height: 700)
        window.setFrame(preservedFrame, display: false)
        sizer.noteManualResize(of: window)

        sizer.fit(
            window: window,
            assetID: URL(fileURLWithPath: "/tmp/second.png"),
            browsingSessionID: browsingSessionID,
            sourceGeometry: .pixels(CGSize(width: 1800, height: 300)),
            display: display
        )

        #expect(window.frame == preservedFrame)
        #expect(
            scaleViewerWindow(sizer, window: window, factor: 1.25, display: display) != nil
        )
        #expect(abs(window.frame.width - preservedFrame.width * 1.25) < 1)
        #expect(abs(window.frame.height - preservedFrame.height * 1.25) < 1)
    }

    @MainActor
    @Test func zoomAfterManualResizeScalesFromTheActualWindowFrame() {
        let window = makeWindow()
        let sizer = ViewerPresentationGeometryController()
        let display = ViewerDisplayContext(
            visibleFrame: CGRect(x: 0, y: 25, width: 2400, height: 1800),
            backingScale: 1
        )
        sizer.fit(
            window: window,
            assetID: URL(fileURLWithPath: "/tmp/manual-resize.png"),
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

        #expect(
            scaleViewerWindow(sizer, window: window, factor: 1.25, display: display) != nil
        )

        #expect(abs(window.frame.width - manuallyResizedFrameSize.width * 1.25) < 1)
        #expect(abs(window.frame.height - manuallyResizedFrameSize.height * 1.25) < 1)
    }

    @MainActor
    @Test func backingScaleTransitionRefitsPixelNaturalSizeBeforeNextZoom() {
        let window = makeWindow()
        let sizer = ViewerPresentationGeometryController()
        let retinaDisplay = ViewerDisplayContext(
            visibleFrame: CGRect(x: 0, y: 25, width: 3200, height: 2200),
            backingScale: 2
        )
        let standardDisplay = ViewerDisplayContext(
            visibleFrame: retinaDisplay.visibleFrame,
            backingScale: 1
        )
        let sourceGeometry = ImageSourceGeometry.pixels(CGSize(width: 2400, height: 1200))
        let assetID = URL(fileURLWithPath: "/tmp/backing.png")

        sizer.fit(
            window: window,
            assetID: assetID,
            sourceGeometry: sourceGeometry,
            display: retinaDisplay
        )
        #expect(window.contentRect(forFrameRect: window.frame).size == CGSize(width: 1200, height: 600))
        #expect(
            scaleViewerWindow(sizer, window: window, factor: 1.25, display: retinaDisplay) != nil
        )

        sizer.fit(
            window: window,
            assetID: assetID,
            sourceGeometry: sourceGeometry,
            display: standardDisplay
        )
        #expect(window.contentRect(forFrameRect: window.frame).size == CGSize(width: 2400, height: 1200))

        #expect(
            scaleViewerWindow(sizer, window: window, factor: 1.25, display: standardDisplay)
                != nil
        )
        #expect(window.contentRect(forFrameRect: window.frame).size == CGSize(width: 3000, height: 1500))
    }
}
