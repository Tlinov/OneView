import AppKit
@testable import OneView
@testable import OneViewApplication
import Testing

@Suite(.serialized)
struct ViewerWindowMorphIntegrationTests {
    @MainActor
    @Test func visibleImageChangeMorphsTheRealWindowAroundItsCenter() throws {
        let fixture = try makeFixture(shouldReduceMotion: false)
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

        let intermediateFrame = try #require(waitForIntermediateFrame(
            in: fixture.window,
            from: sourceFrame,
            to: targetFrame,
            tolerance: fixture.pixelTolerance
        ))
        #expect(abs(intermediateFrame.midX - sourceFrame.midX) <= fixture.pixelTolerance)
        #expect(abs(intermediateFrame.midY - sourceFrame.midY) <= fixture.pixelTolerance)

        runMainLoop(for: 1.2)
        #expect(framesMatch(fixture.window.frame, targetFrame, tolerance: fixture.pixelTolerance))
    }

    @MainActor
    @Test func rapidNavigationRetargetsTheExistingMorphToTheLatestShape() throws {
        let fixture = try makeFixture(shouldReduceMotion: false)
        defer { fixture.close() }

        _ = fixture.controller.fitPresentedImage(
            .asset(URL(fileURLWithPath: "/tmp/portrait.png")),
            sourceGeometry: .points(fixture.portraitSize),
            browsingSessionID: fixture.browsingSessionID
        )
        runMainLoop(for: 0.045)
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

        runMainLoop(for: 1.2)
        #expect(framesMatch(fixture.window.frame, targetFrame, tolerance: fixture.pixelTolerance))
    }

    @MainActor
    @Test func hiddenWindowAndReduceMotionApplyTheFinalShapeImmediately() throws {
        let hiddenFixture = try makeFixture(shouldReduceMotion: false, showWindow: false)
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

        let reducedFixture = try makeFixture(shouldReduceMotion: true)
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
    @Test func pagesRefinementAndKeepSizeStayImmediateAndStable() throws {
        let fixture = try makeFixture(shouldReduceMotion: false)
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
        let keepSizeFixture = try makeFixture(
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
    ) throws -> WindowMorphFixture {
        _ = NSApplication.shared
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
            window.orderFrontRegardless()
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
        let scale = max(window.backingScaleFactor, 1)
        let minX = (proposedFrame.minX * scale).rounded() / scale
        let minY = (proposedFrame.minY * scale).rounded() / scale
        let maxX = (proposedFrame.maxX * scale).rounded() / scale
        let maxY = (proposedFrame.maxY * scale).rounded() / scale
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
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
    ) -> CGRect? {
        let deadline = Date().addingTimeInterval(1)
        while Date() < deadline {
            runMainLoop(for: 0.01)
            let frame = window.frame
            let leftSource = !framesMatch(frame, sourceFrame, tolerance: tolerance)
            let hasNotReachedTarget = !framesMatch(frame, targetFrame, tolerance: tolerance)
            if leftSource, hasNotReachedTarget {
                return frame
            }
        }
        return nil
    }

    @MainActor
    private func runMainLoop(for duration: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(duration))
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
