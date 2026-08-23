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

extension ViewerGeometryControllerTests {
    @MainActor
    @Test func implicitWindowScalerUsesTheDisplayThatEstablishedTheFit() throws {
        let window = makeWindow()
        let sizer = ViewerPresentationGeometryController()
        let fittedDisplay = ViewerDisplayContext(
            visibleFrame: CGRect(x: 4000, y: 25, width: 8000, height: 6000),
            backingScale: 2
        )

        sizer.fit(
            window: window,
            assetID: URL(fileURLWithPath: "/tmp/display-owned-zoom.png"),
            sourceGeometry: .pixels(CGSize(width: 1200, height: 800)),
            display: fittedDisplay
        )

        let plan = try #require(sizer.windowScaler(for: window).plan(4))

        #expect(plan.magnification == 4)
        #expect(plan.backingScale == fittedDisplay.backingScale)
        #expect(fittedDisplay.visibleFrame.contains(plan.targetFrame))
    }

    @MainActor
    @Test func renameKeepsTheFittedSessionAndItsCurrentWindowZoom() {
        let window = makeWindow()
        let sizer = ViewerPresentationGeometryController()
        let display = ViewerDisplayContext(
            visibleFrame: CGRect(x: 0, y: 25, width: 2200, height: 1400),
            backingScale: 1
        )
        let presentationSessionID = UUID()
        let geometry = ImageSourceGeometry.pixels(CGSize(width: 800, height: 500))
        sizer.fit(
            window: window,
            assetID: URL(fileURLWithPath: "/tmp/before.png"),
            presentationSessionID: presentationSessionID,
            sourceGeometry: geometry,
            display: display
        )
        #expect(
            scaleViewerWindow(sizer, window: window, factor: 1.25, display: display) != nil
        )
        let zoomedFrame = window.frame

        sizer.fit(
            window: window,
            assetID: URL(fileURLWithPath: "/tmp/after.png"),
            presentationSessionID: presentationSessionID,
            sourceGeometry: geometry,
            display: display
        )

        #expect(window.frame == zoomedFrame)
    }

    @MainActor
    @Test func zoomFillsTheSyntheticDisplayUsingARealWindow() {
        let window = makeWindow()
        let sizer = ViewerPresentationGeometryController()
        let display = ViewerDisplayContext(
            visibleFrame: CGRect(x: 0, y: 25, width: 1600, height: 1000),
            backingScale: 1
        )
        sizer.fit(
            window: window,
            assetID: URL(fileURLWithPath: "/tmp/image.png"),
            sourceGeometry: .pixels(CGSize(width: 800, height: 500)),
            display: display
        )

        #expect(scaleViewerWindow(sizer, window: window, factor: 2, display: display) != nil)
        #expect(window.frame == display.visibleFrame)
    }

    @MainActor
    @Test func windowZoomPlanLeavesTheVisibleWindowUntouchedUntilItsCanvasIsReady() throws {
        let window = makeWindow()
        let sizer = ViewerPresentationGeometryController()
        let display = ViewerDisplayContext(
            visibleFrame: CGRect(x: 0, y: 25, width: 1600, height: 1000),
            backingScale: 1
        )
        sizer.fit(
            window: window,
            assetID: URL(fileURLWithPath: "/tmp/staged-window-zoom.png"),
            sourceGeometry: .pixels(CGSize(width: 800, height: 500)),
            display: display
        )
        let sourceFrame = window.frame
        let scaler = sizer.windowScaler(for: window, display: display)

        let plan = try #require(scaler.plan(1.25))

        #expect(window.frame == sourceFrame)
        #expect(plan.sourceFrame == sourceFrame)
        #expect(plan.targetFrame != sourceFrame)
        let transition = try #require(scaler.commit(plan))
        #expect(window.frame == plan.targetFrame)
        #expect(transition.contentSize == window.contentRect(forFrameRect: window.frame).size)
    }

    @MainActor
    @Test func fullScreenLeavesWindowSizingToAppKitSoCanvasZoomCanTakeOver() {
        let window = FullScreenTestWindow(
            contentRect: CGRect(x: 200, y: 200, width: 800, height: 500),
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        let sizer = ViewerPresentationGeometryController()
        let display = ViewerDisplayContext(
            visibleFrame: CGRect(x: 0, y: 25, width: 1600, height: 1000),
            backingScale: 1
        )
        let frame = window.frame
        sizer.fit(
            window: window,
            assetID: URL(fileURLWithPath: "/tmp/fullscreen.png"),
            sourceGeometry: .pixels(CGSize(width: 800, height: 500)),
            display: display
        )

        #expect(window.frame == frame)
        #expect(
            scaleViewerWindow(sizer, window: window, factor: 1.25, display: display) == nil
        )
        #expect(window.frame == frame)
    }

    @MainActor
    @Test func zoomOutLeavesTheScreenBoundaryWithoutLatentWindowScale() {
        let window = makeWindow()
        let sizer = ViewerPresentationGeometryController()
        let display = ViewerDisplayContext(
            visibleFrame: CGRect(x: 0, y: 25, width: 1600, height: 1000),
            backingScale: 1
        )
        sizer.fit(
            window: window,
            assetID: URL(fileURLWithPath: "/tmp/image.png"),
            sourceGeometry: .pixels(CGSize(width: 800, height: 500)),
            display: display
        )

        #expect(scaleViewerWindow(sizer, window: window, factor: 10, display: display) != nil)
        #expect(window.frame == display.visibleFrame)
        #expect(scaleViewerWindow(sizer, window: window, factor: 0.8, display: display) != nil)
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

        let sizer = ViewerPresentationGeometryController()
        let display = ViewerDisplayContext(
            visibleFrame: CGRect(x: 0, y: 25, width: 1600, height: 1000),
            backingScale: 1
        )
        sizer.fit(
            window: window,
            assetID: URL(fileURLWithPath: "/tmp/image.png"),
            sourceGeometry: .pixels(imageSize),
            display: display
        )
        scrollView.layoutSubtreeIfNeeded()
        scrollView.fitImage()

        let initialFrame = window.frame
        let initialMagnification = scrollView.magnification
        var magnificationWhenWindowResizes: CGFloat?
        let scaler = sizer.windowScaler(for: window, display: display)
        scrollView.windowScaler = ViewerWindowScaler(
            plan: { factor in
                let plan = scaler.plan(factor)
                if plan != nil {
                    magnificationWhenWindowResizes = scrollView.magnification
                }
                return plan
            },
            commit: scaler.commit
        )

        scrollView.zoom(by: 1.25)
        scrollView.layoutSubtreeIfNeeded()

        #expect(window.frame.width > initialFrame.width)
        #expect(window.frame.height == display.visibleFrame.height)
        #expect(abs((magnificationWhenWindowResizes ?? 0) - initialMagnification) < 0.001)
        let coveringMagnification = ImageDisplayGeometry.coveringMagnification(
            imageSize: imageSize,
            viewport: scrollView.contentSize
        )
        #expect(abs(scrollView.magnification - coveringMagnification) < 0.001)
        #expect(scrollView.allowsScrollPanning)
    }

    @MainActor
    @Test func refitsARealWindowWhenNavigationChangesTheImageShape() {
        let window = makeWindow()
        let sizer = ViewerPresentationGeometryController()
        let display = ViewerDisplayContext(
            visibleFrame: CGRect(x: 0, y: 25, width: 1600, height: 1000),
            backingScale: 1
        )

        sizer.fit(
            window: window,
            assetID: URL(fileURLWithPath: "/tmp/landscape.png"),
            sourceGeometry: .pixels(CGSize(width: 1200, height: 800)),
            display: display
        )
        sizer.fit(
            window: window,
            assetID: URL(fileURLWithPath: "/tmp/wide.png"),
            sourceGeometry: .pixels(CGSize(width: 2290, height: 120)),
            display: display
        )

        let contentSize = window.contentRect(forFrameRect: window.frame).size
        #expect(abs(contentSize.width / contentSize.height - 2290.0 / 120.0) < 0.05)
        #expect(contentSize.width == display.visibleFrame.width)
        #expect(contentSize.height < ViewerWindowSizingPolicy.minimumViewport.height)
    }

    @MainActor
    @Test func textDocumentsRestoreAComfortableCanvasAfterTinyMedia() {
        let window = makeWindow()
        let sizer = ViewerPresentationGeometryController()
        let display = ViewerDisplayContext(
            visibleFrame: CGRect(x: 0, y: 25, width: 1600, height: 1000),
            backingScale: 2
        )
        sizer.fit(
            window: window,
            assetID: URL(fileURLWithPath: "/tmp/extreme.png"),
            sourceGeometry: .pixels(CGSize(width: 100, height: 2000)),
            display: display
        )
        sizer.fitTextDocument(
            window: window,
            assetID: URL(fileURLWithPath: "/tmp/readme.md"),
            display: display
        )

        let contentSize = window.contentRect(forFrameRect: window.frame).size
        let a4PortraitRatio = 210.0 / 297.0
        #expect(contentSize.height == 960)
        #expect(abs(contentSize.width - contentSize.height * a4PortraitRatio) < 0.5)
        #expect(window.contentMinSize == CGSize(width: 520, height: 360))
        #expect(display.visibleFrame.contains(window.frame))
    }

    @MainActor
    @Test func textDocumentZoomKeepsItsFittedA4ShapeAtTheScreenBoundary() {
        let window = makeWindow()
        let sizer = ViewerPresentationGeometryController()
        let display = ViewerDisplayContext(
            visibleFrame: CGRect(x: 0, y: 25, width: 1800, height: 1400),
            backingScale: 2
        )
        sizer.fitTextDocument(
            window: window,
            assetID: URL(fileURLWithPath: "/tmp/ratio.md"),
            display: display
        )
        let fittedContent = window.contentRect(forFrameRect: window.frame).size

        var transitions = 0
        while scaleViewerWindow(sizer, window: window, factor: 1.25, display: display) != nil {
            transitions += 1
        }

        let maximumContent = window.contentRect(forFrameRect: window.frame).size
        #expect(transitions > 0)
        #expect(abs(maximumContent.width / maximumContent.height
                - fittedContent.width / fittedContent.height) < 0.001)
        #expect(window.frame.height == display.visibleFrame.height)
        #expect(window.frame.width < display.visibleFrame.width)
    }

    @MainActor
    @Test func textDocumentAbsoluteScaleCrossesTheWindowBoundaryWithoutLosingFactor() throws {
        let window = makeWindow()
        let sizer = ViewerPresentationGeometryController()
        let display = ViewerDisplayContext(
            visibleFrame: CGRect(x: 0, y: 25, width: 1800, height: 1400),
            backingScale: 2
        )
        sizer.fitTextDocument(
            window: window,
            assetID: URL(fileURLWithPath: "/tmp/absolute-scale.md"),
            display: display
        )
        let fittedFrame = window.frame

        let detailedPlan = try #require(sizer.planTextDocumentScale(
            window: window,
            magnification: 1.8,
            display: display
        ))
        #expect(window.frame == fittedFrame)
        let detailed = try #require(sizer.commitTextDocumentScale(
            window: window,
            plan: detailedPlan,
            display: display
        ))
        #expect(detailed.documentMagnification == 1.8)
        #expect(detailed.windowMagnification < detailed.documentMagnification)
        #expect(window.frame.height == display.visibleFrame.height)

        let restoredPlan = try #require(sizer.planTextDocumentScale(
            window: window,
            magnification: 1,
            display: display
        ))
        let restored = try #require(sizer.commitTextDocumentScale(
            window: window,
            plan: restoredPlan,
            display: display
        ))
        #expect(restored.documentMagnification == 1)
        #expect(restored.windowMagnification == 1)
        #expect(window.frame == fittedFrame)
    }

    @MainActor
    @Test func sameTextDocumentRefitsWhenItsDisplayCapacityChanges() {
        let window = makeWindow()
        let sizer = ViewerPresentationGeometryController()
        let assetID = URL(fileURLWithPath: "/tmp/display-transition.md")
        let largeDisplay = ViewerDisplayContext(
            visibleFrame: CGRect(x: 0, y: 25, width: 1800, height: 1400),
            backingScale: 2
        )
        let compactDisplay = ViewerDisplayContext(
            visibleFrame: CGRect(x: 1800, y: 25, width: 900, height: 600),
            backingScale: 1
        )

        sizer.fitTextDocument(window: window, assetID: assetID, display: largeDisplay)
        let largeFrame = window.frame
        sizer.fitTextDocument(window: window, assetID: assetID, display: compactDisplay)

        #expect(window.frame != largeFrame)
        #expect(compactDisplay.visibleFrame.contains(window.frame))
        let contentSize = window.contentRect(forFrameRect: window.frame).size
        #expect(abs(contentSize.width / contentSize.height - 210.0 / 297.0) < 0.002)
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

private extension ViewerGeometryControllerTests {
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
