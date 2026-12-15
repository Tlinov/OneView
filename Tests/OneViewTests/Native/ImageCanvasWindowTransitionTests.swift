import AppKit
@testable import OneView
import Testing

@MainActor
final class WindowTargetSpyView: NSView, ImageCanvasWindowTargetResponding {
    private(set) var surfaceTransitions: [ImageCanvasWindowSurfaceTransitionChange] = []

    func imageCanvasWindowSurfaceTransitionDidChange(
        _ change: ImageCanvasWindowSurfaceTransitionChange
    ) {
        surfaceTransitions.append(change)
    }
}

extension ImageCanvasScrollViewTests {
    @MainActor
    @Test func fileShapeRetargetPublishesTheLatestRevisionAndOneRetirement() throws {
        let size = CGSize(width: 400, height: 200)
        let scrollView = ImageCanvasScrollView(frame: CGRect(origin: .zero, size: size))
        let documentView = WindowTargetSpyView(frame: CGRect(origin: .zero, size: size))
        scrollView.contentScalingMode = .documentResize
        scrollView.documentView = documentView
        let firstTarget = CGSize(width: 300, height: 600)
        let latestTarget = CGSize(width: 900, height: 450)

        scrollView.setWindowTargetViewport(firstTarget)
        scrollView.setWindowTargetViewport(latestTarget)
        scrollView.setWindowTargetViewport(nil)

        let first = try #require(documentView.surfaceTransitions[0].activeTransition)
        let latest = try #require(documentView.surfaceTransitions[1].activeTransition)
        #expect(first.targetViewport == firstTarget)
        #expect(latest.targetViewport == latestTarget)
        #expect(latest.revision > first.revision)
        #expect(documentView.surfaceTransitions[2] == .retired(revision: latest.revision))
        #expect(documentView.surfaceTransitions.count == 3)
    }

    @MainActor
    @Test func windowZoomCoversThePlannedAndAchievedViewportBeforeEitherCanAppear() {
        let imageSize = CGSize(width: 400, height: 200)
        let scrollView = makeScrollView(imageSize: imageSize, viewportSize: imageSize)
        let plannedViewport = CGSize(
            width: imageSize.width * 1.1,
            height: imageSize.height * 1.1
        )
        let achievedViewport = CGSize(width: 441, height: 221)
        var stagedSize: CGSize?
        scrollView.windowScaler = viewerWindowScalerFixture(
            plan: { _ in plannedViewport },
            commit: { _ in
                stagedSize = CGSize(
                    width: imageSize.width * scrollView.magnification,
                    height: imageSize.height * scrollView.magnification
                )
                scrollView.frame.size = achievedViewport
                scrollView.layoutSubtreeIfNeeded()
                return achievedViewport
            }
        )

        scrollView.zoom(by: 1.1)

        let observedStagedSize = stagedSize ?? .zero
        #expect(observedStagedSize.width >= plannedViewport.width)
        #expect(observedStagedSize.height >= plannedViewport.height)
        let finalSize = CGSize(
            width: imageSize.width * scrollView.magnification,
            height: imageSize.height * scrollView.magnification
        )
        #expect(finalSize.width >= achievedViewport.width)
        #expect(finalSize.height >= achievedViewport.height)
        #expect(finalSize.width - achievedViewport.width <= 1.001)
        #expect(finalSize.height - achievedViewport.height <= 1.001)
    }

    @MainActor
    @Test func windowZoomDoesNotAdvertiseAFileShapeMorphToTheNativeRenderer() {
        let size = CGSize(width: 400, height: 200)
        let scrollView = ImageCanvasScrollView(frame: CGRect(origin: .zero, size: size))
        let documentView = WindowTargetSpyView(frame: CGRect(origin: .zero, size: size))
        scrollView.contentScalingMode = .documentResize
        scrollView.documentView = documentView
        scrollView.updateImagePointSize(size)
        scrollView.fitImage()
        scrollView.windowScaler = viewerWindowScalerFixture { _ in
            CGSize(width: 440, height: 220)
        }

        scrollView.zoom(by: 1.1)

        #expect(documentView.surfaceTransitions.isEmpty)
    }

    @MainActor
    @Test func retiringAnUnreachedTargetRecentersAResponsiveDocumentInsteadOfPinningIt() {
        let sourceSize = CGSize(width: 400, height: 200)
        let scrollView = ImageCanvasScrollView(
            frame: CGRect(origin: .zero, size: sourceSize)
        )
        let documentView = NSView(frame: CGRect(origin: .zero, size: sourceSize))
        scrollView.contentScalingMode = .documentResize
        scrollView.documentView = documentView
        scrollView.updateImagePointSize(sourceSize)
        scrollView.fitImage(viewport: CGSize(width: 800, height: 400))

        scrollView.frame.size = CGSize(width: 600, height: 300)
        scrollView.contentView.frame = scrollView.bounds
        scrollView.layout()
        #expect(scrollView.windowTargetViewport == CGSize(width: 800, height: 400))
        #expect(documentView.frame.size == scrollView.contentSize)

        scrollView.setWindowTargetViewport(nil)
        scrollView.layout()
        #expect(scrollView.windowTargetViewport == nil)
        #expect(documentView.frame.size == scrollView.contentSize)
        #expect(scrollView.contentView.bounds.origin == .zero)
    }

    @MainActor
    @Test func windowMorphStretchesOneRasterWithoutRenderChurn() throws {
        let imageSize = CGSize(width: 600, height: 1200)
        let targetViewport = CGSize(width: 450, height: 900)
        let scrollView = makeScrollView(
            imageSize: imageSize,
            viewportSize: CGSize(width: 900, height: 400)
        )
        var renderedMagnifications: [CGFloat] = []
        scrollView.magnificationChanged = { renderedMagnifications.append($0) }

        scrollView.fitImage(viewport: targetViewport)
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        renderedMagnifications.removeAll()
        let targetMagnification = scrollView.magnification
        var directions: [NavigationDirection] = []
        scrollView.navigateHorizontally = { directions.append($0) }
        try scrollView.scrollWheel(with: #require(horizontalScrollEvent(delta: 1)))
        #expect(directions == [.next])
        #expect(!scrollView.allowsScrollPanning)

        for viewport in [
            CGSize(width: 800, height: 500),
            CGSize(width: 700, height: 600),
            CGSize(width: 600, height: 700),
            CGSize(width: 500, height: 800),
            targetViewport,
        ] {
            scrollView.frame.size = viewport
            scrollView.layoutSubtreeIfNeeded()
            #expect(abs(scrollView.magnification - targetMagnification) < 0.001)
            let documentView = try #require(scrollView.documentView)
            let renderedSize = CGSize(
                width: documentView.frame.width * scrollView.magnification,
                height: documentView.frame.height * scrollView.magnification
            )
            #expect(abs(renderedSize.width - scrollView.contentSize.width) < 0.001)
            #expect(abs(renderedSize.height - scrollView.contentSize.height) < 0.001)
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        #expect(renderedMagnifications.isEmpty)

        scrollView.frame.size = CGSize(width: 300, height: 600)
        scrollView.layoutSubtreeIfNeeded()
        #expect(abs(scrollView.magnification - 0.5) < 0.001)
    }

    @MainActor
    @Test func subpixelFitAfterZoomRoundTripNavigatesWithoutMovingTheCanvas() throws {
        let viewport = CGSize(width: 360, height: 510)
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: viewport),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        let backingScale = window.backingScaleFactor
        let imageWidth: CGFloat = 297.5
        let fittedScale = viewport.width / imageWidth
        let imageHeight = (viewport.height + 0.75 / backingScale) / fittedScale
        let scrollView = makeScrollView(
            imageSize: CGSize(width: imageWidth, height: imageHeight),
            viewportSize: viewport
        )
        window.contentView = scrollView
        scrollView.fitImage()
        scrollView.zoom(by: 1.25)
        scrollView.zoom(by: 0.8)
        let origin = scrollView.contentView.bounds.origin
        var directions: [NavigationDirection] = []
        scrollView.navigatePagesVertically = { directions.append($0) }

        try scrollView.scrollWheel(with: #require(verticalScrollEvent(delta: 1)))

        #expect(directions == [.next])
        #expect(scrollView.contentView.bounds.origin == origin)
        #expect(!scrollView.allowsScrollPanning)
    }

    @MainActor
    @Test func backingPropertyChangesRepublishTheCurrentMagnification() {
        let scrollView = makeScrollView()
        scrollView.changeMagnification(by: 1.5)
        var reportedMagnification: CGFloat?
        scrollView.magnificationChanged = { reportedMagnification = $0 }

        scrollView.viewDidChangeBackingProperties()

        #expect(reportedMagnification == scrollView.magnification)
    }

    @MainActor
    @Test func mouseWheelZoomsStillImageInAndOut() throws {
        let scrollView = makeScrollView()
        let fittedMagnification = scrollView.magnification

        try scrollView.scrollWheel(with: #require(verticalScrollEvent(delta: 1)))
        #expect(scrollView.magnification > fittedMagnification)

        try scrollView.scrollWheel(with: #require(verticalScrollEvent(delta: -1)))
        #expect(abs(scrollView.magnification - fittedMagnification) < 0.001)
    }

    @MainActor
    @Test func actualSizeToggleOnOneToOneFittedCanvasZoomsInAndReturnsToFit() {
        let scrollView = makeScrollView(
            imageSize: CGSize(width: 600, height: 400),
            viewportSize: CGSize(width: 600, height: 400)
        )
        #expect(abs(scrollView.magnification - 1) < 0.001)

        scrollView.toggleActualSize(centeredAt: CGPoint(x: 120, y: 80))
        #expect(abs(scrollView.magnification - 2) < 0.001)

        scrollView.toggleActualSize(centeredAt: CGPoint(x: 120, y: 80))
        #expect(abs(scrollView.magnification - 1) < 0.001)
    }

    @MainActor
    @Test func trackpadRotationUpdatesQuarterTurnsAndRefitsOrientedGeometry() {
        let scrollView = makeScrollView(
            imageSize: CGSize(width: 600, height: 400),
            viewportSize: CGSize(width: 600, height: 400)
        )

        scrollView.handleRotationGesture(phase: .began, rotation: -15)
        #expect(scrollView.quarterTurns == 0)

        scrollView.handleRotationGesture(phase: .changed, rotation: -20)
        #expect(scrollView.quarterTurns == 1)
        #expect(scrollView.imagePointSize == CGSize(width: 400, height: 600))
        scrollView.handleRotationGesture(phase: .ended, rotation: 0)

        scrollView.handleRotationGesture(phase: .began, rotation: 32)
        #expect(scrollView.quarterTurns == 0)
        #expect(scrollView.imagePointSize == CGSize(width: 600, height: 400))
        scrollView.handleRotationGesture(phase: .ended, rotation: 0)
    }

    @MainActor
    func preciseScrollEvent(
        horizontalDelta: Int32,
        verticalDelta: Int32
    ) -> NSEvent? {
        guard let event = CGEvent(
            scrollWheelEvent2Source: nil,
            units: .pixel,
            wheelCount: 2,
            wheel1: verticalDelta,
            wheel2: horizontalDelta,
            wheel3: 0
        ) else { return nil }
        event.flags = []
        return NSEvent(cgEvent: event)
    }
}

private extension ImageCanvasWindowSurfaceTransitionChange {
    var activeTransition: ImageCanvasWindowSurfaceTransition? {
        guard case let .active(transition) = self else { return nil }
        return transition
    }
}
