import AppKit
@testable import OneView
@testable import OneViewApplication
import Testing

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
        sizer.attach(to: window)

        let replacementSize = sizer.fitPresentedImage(
            .asset(URL(fileURLWithPath: "/tmp/display-owned-replacement.png")),
            sourceGeometry: .pixels(CGSize(width: 1200, height: 800)),
            browsingSessionID: UUID()
        )

        let plan = try #require(sizer.windowScaler(for: window).plan(4, nil))

        #expect(replacementSize == CGSize(width: 600, height: 400))
        #expect(sizer.fittedRequest?.backingScale == fittedDisplay.backingScale)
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

        let plan = try #require(scaler.plan(1.25, nil))

        #expect(window.frame == sourceFrame)
        #expect(plan.sourceFrame == sourceFrame)
        #expect(plan.targetFrame != sourceFrame)
        let transition = try #require(scaler.commit(plan))
        #expect(window.frame == plan.targetFrame)
        #expect(transition.contentSize == window.contentRect(forFrameRect: window.frame).size)
    }

    @MainActor
    @Test func windowZoomPlanPreservesTheGesturePositionInsideTitledContent() throws {
        let window = makeWindow()
        let sizer = ViewerPresentationGeometryController()
        let display = ViewerDisplayContext(
            visibleFrame: CGRect(x: 0, y: 25, width: 3000, height: 2000),
            backingScale: 2
        )
        sizer.fit(
            window: window,
            assetID: URL(fileURLWithPath: "/tmp/anchored-window-zoom.svg"),
            sourceGeometry: .pixels(CGSize(width: 800, height: 500)),
            display: display
        )
        let sourceContent = window.contentRect(forFrameRect: window.frame)
        let expectedPosition = CGPoint(x: 0.83, y: 0.24)
        let screenAnchor = CGPoint(
            x: sourceContent.minX + sourceContent.width * expectedPosition.x,
            y: sourceContent.minY + sourceContent.height * expectedPosition.y
        )

        let plan = try #require(
            sizer.windowScaler(for: window, display: display).plan(1.25, screenAnchor)
        )
        let targetContent = window.contentRect(forFrameRect: plan.targetFrame)
        let achievedPosition = CGPoint(
            x: (screenAnchor.x - targetContent.minX) / targetContent.width,
            y: (screenAnchor.y - targetContent.minY) / targetContent.height
        )

        #expect(abs(achievedPosition.x - expectedPosition.x) <= 0.5 / targetContent.width)
        #expect(abs(achievedPosition.y - expectedPosition.y) <= 0.5 / targetContent.height)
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
            plan: { factor, screenAnchor in
                let plan = scaler.plan(factor, screenAnchor)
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
    @Test func textDocumentWindowZoomUsesTheOrdinaryScreenBoundary() {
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
        var transitions = 0
        while scaleViewerWindow(sizer, window: window, factor: 1.25, display: display) != nil {
            transitions += 1
        }

        #expect(transitions > 0)
        #expect(window.frame == display.visibleFrame)
    }

    @MainActor
    @Test func textDocumentWindowScaleUsesTheSharedMaximumAndMinimumBounds() throws {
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

        let maximumMagnification = try #require(sizer.resolveWindowMagnification(
            window: window,
            requestedMagnification: 16,
            display: display
        ))
        let maximumPlan = try #require(sizer.planWindowScale(
            window: window,
            magnification: maximumMagnification,
            display: display
        ))
        #expect(window.frame == fittedFrame)
        _ = try #require(sizer.commitWindowZoom(
            window: window,
            plan: maximumPlan
        ))
        #expect(window.frame == display.visibleFrame)

        let minimumMagnification = try #require(sizer.resolveWindowMagnification(
            window: window,
            requestedMagnification: 0.01,
            display: display
        ))
        let minimumPlan = try #require(sizer.planWindowScale(
            window: window,
            magnification: minimumMagnification,
            display: display
        ))
        _ = try #require(sizer.commitWindowZoom(window: window, plan: minimumPlan))
        #expect(abs(window.frame.width / fittedFrame.width - minimumMagnification) < 0.001)

        let restoredPlan = try #require(sizer.planWindowScale(
            window: window,
            magnification: 1,
            display: display
        ))
        _ = try #require(sizer.commitWindowZoom(
            window: window,
            plan: restoredPlan
        ))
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
    func makeWindow() -> NSWindow {
        NSWindow(
            contentRect: CGRect(x: 200, y: 200, width: 800, height: 500),
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
    }
}
