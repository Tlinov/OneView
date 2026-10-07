import AppKit
@testable import OneView
@testable import OneViewApplication
import Testing

@Suite(.serialized)
struct ViewerWindowMorphIntegrationTests {
    @MainActor
    @Test func visibleImageChangeMorphsTheRealWindowAroundItsCenter() async throws {
        let fixture = try await makeFixture(shouldReduceMotion: false)
        defer { fixture.close() }

        let sourceFrame = fixture.window.frame
        let targetContentSize = try #require(fixture.controller.fitPresentedImage(
            .asset(URL(fileURLWithPath: "/tmp/portrait.png")),
            sourceGeometry: .points(fixture.portraitSize),
            browsingSessionID: fixture.browsingSessionID
        ))
        let targetFrame = expectedFrame(
            contentSize: targetContentSize,
            sourceFrame: sourceFrame,
            window: fixture.window,
            visibleFrame: fixture.visibleFrame
        )
        let expectedDuration = ViewerWindowMorphTimingPolicy().duration(
            from: sourceFrame,
            to: targetFrame
        )
        #expect(expectedDuration > 0.24)

        let intermediateFrame = try #require(await waitForIntermediateFrame(
            in: fixture.window,
            from: sourceFrame,
            to: targetFrame,
            tolerance: fixture.pixelTolerance
        ))
        expectCenteredNativeMorphFrame(
            intermediateFrame,
            from: sourceFrame,
            backingScale: fixture.window.backingScaleFactor
        )

        try await Task.sleep(for: .seconds(1.2))
        #expect(framesMatch(fixture.window.frame, targetFrame, tolerance: fixture.pixelTolerance))
        #expect(fixture.controller.windowMorphOperation == nil)
    }

    @MainActor
    @Test func hiddenWindowAndReduceMotionApplyTheFinalShapeImmediately() async throws {
        let hiddenFixture = try await makeFixture(shouldReduceMotion: false, showWindow: false)
        defer { hiddenFixture.close() }
        let hiddenTarget = try #require(hiddenFixture.controller.fitPresentedImage(
            .asset(URL(fileURLWithPath: "/tmp/hidden-portrait.png")),
            sourceGeometry: .points(hiddenFixture.portraitSize),
            browsingSessionID: hiddenFixture.browsingSessionID
        ))
        #expect(
            hiddenFixture.window.contentRect(forFrameRect: hiddenFixture.window.frame).size
                == hiddenTarget
        )

        let reducedFixture = try await makeFixture(shouldReduceMotion: true)
        defer { reducedFixture.close() }
        let reducedTarget = try #require(reducedFixture.controller.fitPresentedImage(
            .asset(URL(fileURLWithPath: "/tmp/reduced-portrait.png")),
            sourceGeometry: .points(reducedFixture.portraitSize),
            browsingSessionID: reducedFixture.browsingSessionID
        ))
        #expect(
            reducedFixture.window.contentRect(forFrameRect: reducedFixture.window.frame).size
                == reducedTarget
        )
    }

    @MainActor
    @Test func pagesRefinementAndKeepSizeStayImmediateAndStable() async throws {
        let fixture = try await makeFixture(shouldReduceMotion: false)
        defer { fixture.close() }
        let originalFrame = fixture.window.frame
        let pageAsset = ImageAsset(
            url: fixture.initialPresentation.assetID,
            presentationSessionID: fixture.initialPresentation.presentationSessionID
        )
        let pageDecode = try decodedPage(frameIndex: 1, sourceSize: fixture.portraitSize)
        let pagePresentation = MediaPresentationID(
            asset: pageAsset,
            raster: RasterPresentation(
                decode: pageDecode,
                playbackSession: RasterPlaybackSession(autoplay: false)
            )
        )

        _ = fixture.controller.fitPresentedImage(
            pagePresentation,
            sourceGeometry: .points(fixture.portraitSize),
            browsingSessionID: fixture.browsingSessionID
        )
        #expect(fixture.window.frame == originalFrame)

        _ = fixture.controller.fitPresentedImage(
            pagePresentation,
            sourceGeometry: .points(fixture.availableContentSize),
            browsingSessionID: fixture.browsingSessionID
        )
        #expect(fixture.window.frame == originalFrame)

        let preferences = OneViewPreferences()
        preferences.windowBrowsingBehavior = .keepSize
        let keepSizeFixture = try await makeFixture(
            shouldReduceMotion: false,
            preferences: preferences
        )
        defer { keepSizeFixture.close() }
        let preservedFrame = keepSizeFixture.window.frame
        let preservedContentSize = try #require(keepSizeFixture.controller.fitPresentedImage(
            .asset(URL(fileURLWithPath: "/tmp/keep-size.png")),
            sourceGeometry: .points(keepSizeFixture.portraitSize),
            browsingSessionID: keepSizeFixture.browsingSessionID
        ))

        #expect(keepSizeFixture.window.frame == preservedFrame)
        #expect(
            preservedContentSize
                == keepSizeFixture.window.contentRect(forFrameRect: preservedFrame).size
        )
    }

    @MainActor
    @Test func fullScreenLeavesTheCurrentWindowShapeUntouched() {
        let window = ReportedFullScreenWindow(
            contentRect: CGRect(x: 200, y: 200, width: 700, height: 480),
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let controller = ViewerPresentationGeometryController(shouldReduceMotion: { false })
        controller.attach(to: window)
        let browsingSessionID = UUID()
        _ = controller.fitPresentedImage(
            .asset(URL(fileURLWithPath: "/tmp/full-screen-first.png")),
            sourceGeometry: .points(CGSize(width: 700, height: 480)),
            browsingSessionID: browsingSessionID
        )
        window.orderFrontRegardless()
        window.reportsFullScreen = true
        let frame = window.frame
        let preparationViewport = controller.preparationContentSize(
            window: window,
            sourceGeometry: .points(CGSize(width: 360, height: 900)),
            browsingSessionID: browsingSessionID,
            reservedHeight: 80
        )
        let contentSize = window.contentRect(forFrameRect: frame).size
        #expect(preparationViewport == CGSize(width: contentSize.width, height: contentSize.height - 80))

        let viewport = controller.fitPresentedImage(
            .asset(URL(fileURLWithPath: "/tmp/full-screen-second.png")),
            sourceGeometry: .points(CGSize(width: 360, height: 900)),
            browsingSessionID: browsingSessionID
        )

        #expect(window.frame == frame)
        #expect(viewport == window.contentRect(forFrameRect: frame).size)
    }

    @MainActor
    private func makeFixture(
        shouldReduceMotion: Bool,
        showWindow: Bool = true,
        preferences: OneViewPreferences = OneViewPreferences()
    ) async throws -> WindowMorphFixture {
        NativeTestApplication.prepareForVisibleEvidence()
        let window = NSWindow(
            contentRect: CGRect(x: 200, y: 200, width: 640, height: 420),
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let screen = try #require(window.screen ?? NSScreen.main)
        let visibleFrame = screen.visibleFrame
        window.setFrameOrigin(CGPoint(
            x: visibleFrame.midX - window.frame.width / 2,
            y: visibleFrame.midY - window.frame.height / 2
        ))
        let availableContentSize = window.contentRect(forFrameRect: visibleFrame).size
        let wideSize = CGSize(
            width: max(600, availableContentSize.width * 0.68),
            height: max(240, availableContentSize.height * 0.32)
        )
        let portraitSize = CGSize(
            width: max(360, availableContentSize.width * 0.28),
            height: max(480, availableContentSize.height * 0.72)
        )
        let controller = ViewerPresentationGeometryController(
            preferences: preferences,
            shouldReduceMotion: { shouldReduceMotion }
        )
        controller.attach(to: window)
        let browsingSessionID = UUID()
        let initialPresentation = MediaPresentationID.asset(
            URL(fileURLWithPath: "/tmp/wide.png")
        )
        _ = controller.fitPresentedImage(
            initialPresentation,
            sourceGeometry: .points(wideSize),
            browsingSessionID: browsingSessionID
        )
        if showWindow {
            NativeTestApplication.present(window)
            let deadline = ContinuousClock.now.advanced(by: .seconds(1))
            while window.backingScaleFactor != screen.backingScaleFactor, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(5))
            }
            #expect(window.backingScaleFactor == screen.backingScaleFactor)
        }
        return WindowMorphFixture(
            window: window,
            controller: controller,
            browsingSessionID: browsingSessionID,
            initialPresentation: initialPresentation,
            availableContentSize: availableContentSize,
            portraitSize: portraitSize,
            visibleFrame: visibleFrame,
            pixelTolerance: 0.5 / max(screen.backingScaleFactor, 1)
        )
    }

    @MainActor
    private func expectedFrame(
        contentSize: CGSize,
        sourceFrame: CGRect,
        window: NSWindow,
        visibleFrame: CGRect
    ) -> CGRect {
        let frameSize = window.frameRect(
            forContentRect: CGRect(origin: .zero, size: contentSize)
        ).size
        let proposedFrame = ViewerWindowSizingPolicy().constrainedFrame(
            size: frameSize,
            around: CGPoint(x: sourceFrame.midX, y: sourceFrame.midY),
            visibleFrame: visibleFrame
        )
        let scale = (window.screen ?? NSScreen.main)?.backingScaleFactor ?? window.backingScaleFactor
        return ViewerWindowSizingPolicy().pixelAlignedFrame(proposedFrame, backingScale: scale)
    }

    private func decodedPage(
        frameIndex: Int,
        sourceSize: CGSize
    ) throws -> RasterDecode {
        let context = try #require(CGContext(
            data: nil,
            width: 2,
            height: 2,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        return try RasterDecode(
            image: #require(context.makeImage()),
            sourceGeometry: .points(sourceSize),
            formatName: "TEST",
            frameIndex: frameIndex,
            frameCount: 2,
            frameDuration: nil,
            temporalModel: .pages(count: 2)
        )
    }

    private func framesMatch(_ lhs: CGRect, _ rhs: CGRect, tolerance: CGFloat) -> Bool {
        abs(lhs.minX - rhs.minX) <= tolerance
            && abs(lhs.minY - rhs.minY) <= tolerance
            && abs(lhs.width - rhs.width) <= tolerance
            && abs(lhs.height - rhs.height) <= tolerance
    }

    @MainActor
    private func waitForIntermediateFrame(
        in window: NSWindow,
        from sourceFrame: CGRect,
        to targetFrame: CGRect,
        tolerance: CGFloat
    ) async throws -> CGRect? {
        let deadline = ContinuousClock.now.advanced(by: .seconds(1))
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
            let frame = window.frame
            let leftSource = !framesMatch(frame, sourceFrame, tolerance: tolerance)
            let hasNotReachedTarget = !framesMatch(frame, targetFrame, tolerance: tolerance)
            if leftSource, hasNotReachedTarget {
                return frame
            }
        }
        return nil
    }
}

extension ViewerWindowMorphIntegrationTests {
    private func expectCenteredNativeMorphFrame(
        _ frame: CGRect,
        from source: CGRect,
        backingScale: CGFloat
    ) {
        // NSWindow's spring rounds origin and size independently to whole
        // points. Changing odd/even dimensions can shift its center by 0.5 pt.
        let centeredX = source.midX - frame.width / 2
        let centeredY = source.midY - frame.height / 2
        #expect(frame.minX == centeredX.rounded(.down) || frame.minX == centeredX.rounded(.up))
        #expect(frame.minY == centeredY.rounded(.down) || frame.minY == centeredY.rounded(.up))
        let maximumError = ReleasePerformanceBudgets.shared.manifest.interaction.maximumAnchorErrorPhysicalPixels
        #expect(Double(abs(frame.midX - source.midX) * backingScale) <= maximumError)
        #expect(Double(abs(frame.midY - source.midY) * backingScale) <= maximumError)
    }

    @MainActor
    @Test func rapidNavigationRetargetsTheExistingMorphToTheLatestShape() async throws {
        let fixture = try await makeFixture(shouldReduceMotion: false)
        defer { fixture.close() }

        _ = fixture.controller.fitPresentedImage(
            .asset(URL(fileURLWithPath: "/tmp/portrait.png")),
            sourceGeometry: .points(fixture.portraitSize),
            browsingSessionID: fixture.browsingSessionID
        )
        let firstOperationID = try #require(fixture.controller.windowMorphOperation?.id)
        try await Task.sleep(for: .milliseconds(45))
        let retargetSourceFrame = fixture.window.frame
        let squareSide = max(360, min(
            fixture.availableContentSize.width,
            fixture.availableContentSize.height
        ) * 0.42)
        let squareSize = CGSize(width: squareSide, height: squareSide)
        let targetContentSize = try #require(fixture.controller.fitPresentedImage(
            .asset(URL(fileURLWithPath: "/tmp/square.png")),
            sourceGeometry: .points(squareSize),
            browsingSessionID: fixture.browsingSessionID
        ))
        let targetFrame = expectedFrame(
            contentSize: targetContentSize,
            sourceFrame: retargetSourceFrame,
            window: fixture.window,
            visibleFrame: fixture.visibleFrame
        )

        #expect(fixture.controller.windowMorphOperation?.id != firstOperationID)
        #expect(framesMatch(fixture.window.frame, retargetSourceFrame, tolerance: fixture.pixelTolerance))
        _ = try #require(await waitForIntermediateFrame(
            in: fixture.window,
            from: retargetSourceFrame,
            to: targetFrame,
            tolerance: fixture.pixelTolerance
        ))
        try await Task.sleep(for: .seconds(1.2))
        #expect(framesMatch(fixture.window.frame, targetFrame, tolerance: fixture.pixelTolerance))
        #expect(fixture.controller.windowMorphOperation == nil)
    }

    @MainActor
    @Test func immediateReplacementStopsThePreviousMorphAtItsReachedFrame() async throws {
        let fixture = try await makeFixture(shouldReduceMotion: false)
        defer { fixture.close() }
        let sourceFrame = fixture.window.frame
        let portraitContent = try #require(fixture.controller.fitPresentedImage(
            .asset(URL(fileURLWithPath: "/tmp/portrait.png")),
            sourceGeometry: .points(fixture.portraitSize),
            browsingSessionID: fixture.browsingSessionID
        ))
        let portraitFrame = expectedFrame(
            contentSize: portraitContent, sourceFrame: sourceFrame,
            window: fixture.window, visibleFrame: fixture.visibleFrame
        )
        _ = try #require(await waitForIntermediateFrame(
            in: fixture.window, from: sourceFrame, to: portraitFrame, tolerance: fixture.pixelTolerance
        ))
        let reachedFrame = fixture.window.frame
        let immediateContent = try #require(fixture.controller.fitPresentedImage(
            .asset(URL(fileURLWithPath: "/tmp/immediate-square.png")),
            sourceGeometry: .points(CGSize(width: 500, height: 500)),
            browsingSessionID: fixture.browsingSessionID,
            animatesWindowTransition: false
        ))
        let immediateFrame = expectedFrame(
            contentSize: immediateContent, sourceFrame: reachedFrame,
            window: fixture.window, visibleFrame: fixture.visibleFrame
        )
        #expect(fixture.controller.windowMorphOperation == nil)
        #expect(framesMatch(fixture.window.frame, immediateFrame, tolerance: fixture.pixelTolerance))
        try await Task.sleep(for: .seconds(1.2))
        #expect(framesMatch(fixture.window.frame, immediateFrame, tolerance: fixture.pixelTolerance))
    }

    @MainActor
    @Test func windowZoomCancelsTheMorphBeforePlanningItsGeometry() async throws {
        let fixture = try await makeFixture(shouldReduceMotion: false)
        defer { fixture.close() }
        let sourceFrame = fixture.window.frame
        let portraitContent = try #require(fixture.controller.fitPresentedImage(
            .asset(URL(fileURLWithPath: "/tmp/portrait.png")),
            sourceGeometry: .points(fixture.portraitSize),
            browsingSessionID: fixture.browsingSessionID
        ))
        let portraitFrame = expectedFrame(
            contentSize: portraitContent, sourceFrame: sourceFrame,
            window: fixture.window, visibleFrame: fixture.visibleFrame
        )
        _ = try #require(await waitForIntermediateFrame(
            in: fixture.window, from: sourceFrame, to: portraitFrame, tolerance: fixture.pixelTolerance
        ))
        let reachedFrame = fixture.window.frame
        let plan = try #require(fixture.controller.planWindowZoom(window: fixture.window, factor: 0.85))
        #expect(fixture.controller.windowMorphOperation == nil)
        #expect(framesMatch(plan.sourceFrame, reachedFrame, tolerance: fixture.pixelTolerance))
        let transition = try #require(fixture.controller.commitWindowZoom(window: fixture.window, plan: plan))
        let zoomedFrame = fixture.window.frame
        #expect(transition.contentSize == fixture.window.contentRect(forFrameRect: zoomedFrame).size)
        #expect(abs(zoomedFrame.width - plan.targetFrame.width) <= fixture.pixelTolerance)
        #expect(abs(zoomedFrame.height - plan.targetFrame.height) <= fixture.pixelTolerance)
        #expect(fixture.controller.zoomState?.anchor == plan.anchor)
        try await Task.sleep(for: .seconds(1.2))
        #expect(fixture.window.frame == zoomedFrame)
        #expect(fixture.controller.zoomState?.frame == zoomedFrame)
        #expect(fixture.controller.zoomState?.anchor == plan.anchor)
    }
}

@MainActor
private final class ReportedFullScreenWindow: NSWindow {
    var reportsFullScreen = false

    override var styleMask: NSWindow.StyleMask {
        get {
            reportsFullScreen ? super.styleMask.union(.fullScreen) : super.styleMask
        }
        set {
            super.styleMask = reportsFullScreen ? newValue.subtracting(.fullScreen) : newValue
        }
    }
}

@MainActor
private struct WindowMorphFixture {
    let window: NSWindow
    let controller: ViewerPresentationGeometryController
    let browsingSessionID: UUID
    let initialPresentation: MediaPresentationID
    let availableContentSize: CGSize
    let portraitSize: CGSize
    let visibleFrame: CGRect
    let pixelTolerance: CGFloat

    func close() {
        window.close()
    }
}
