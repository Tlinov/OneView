import AppKit
@testable import OneView
import Testing

@Suite(.serialized)
struct ImageCanvasScrollViewTests {
    @MainActor
    @Test func backingScaleChangeRecomputesTheCanvasNaturalPointSize() {
        let scrollView = ImageCanvasScrollView(frame: CGRect(x: 0, y: 0, width: 600, height: 400))
        let imageView = NSView(frame: CGRect(x: 0, y: 0, width: 1200, height: 600))
        scrollView.documentView = imageView
        scrollView.imagePointSize = imageView.frame.size
        var receivedScale: CGFloat?
        scrollView.backingScaleChanged = { scale in
            receivedScale = scale
            scrollView.updateImagePointSize(CGSize(width: 2400, height: 1200))
        }

        scrollView.viewDidChangeBackingProperties()

        #expect(receivedScale != nil)
        #expect(scrollView.imagePointSize == CGSize(width: 2400, height: 1200))
        #expect(imageView.frame.size == CGSize(width: 2400, height: 1200))
    }

    @MainActor
    @Test func canvasClampsBothAxesAtItsRealEdges() {
        let scrollView = ImageCanvasScrollView()

        #expect(scrollView.horizontalScrollElasticity == .none)
        #expect(scrollView.verticalScrollElasticity == .none)
        #expect(scrollView.allowsMagnification)
    }

    @MainActor
    @Test func paginatedContentKeepsRigidCanvasEdgesAroundPageNavigation() {
        let scrollView = ImageCanvasScrollView()

        scrollView.navigatePagesVertically = { _ in }
        #expect(scrollView.horizontalScrollElasticity == .none)
        #expect(scrollView.verticalScrollElasticity == .none)
    }

    @MainActor
    @Test func fittedStillImageDoesNotMoveForVerticalScroll() throws {
        let scrollView = makeScrollView()
        let origin = scrollView.contentView.bounds.origin

        try scrollView.scrollWheel(with: #require(verticalScrollEvent(delta: 1)))

        #expect(scrollView.contentView.bounds.origin == origin)
    }

    @MainActor
    @Test func scrollPanningStartsOnlyAfterEnteringDetailZoom() {
        let scrollView = makeScrollView()

        #expect(!scrollView.allowsScrollPanning)

        scrollView.changeMagnification(by: 1.25)
        #expect(scrollView.allowsScrollPanning)

        scrollView.fitImage()
        #expect(!scrollView.allowsScrollPanning)
    }

    @MainActor
    @Test func fittedCanvasNavigatesWhileDetailCanvasKeepsHorizontalPanning() throws {
        let scrollView = makeScrollView()
        var directions: [NavigationDirection] = []
        scrollView.navigateHorizontally = { directions.append($0) }

        try scrollView.scrollWheel(with: #require(horizontalScrollEvent(delta: 1)))
        #expect(directions == [.next])

        scrollView.changeMagnification(by: 1.25)
        try scrollView.scrollWheel(with: #require(preciseScrollEvent(
            horizontalDelta: -10,
            verticalDelta: 0
        )))
        #expect(directions == [.next])
    }

    @MainActor
    @Test func fittedDocumentNavigatesPagesVertically() throws {
        let scrollView = makeScrollView()
        var directions: [NavigationDirection] = []
        scrollView.navigatePagesVertically = { directions.append($0) }

        try scrollView.scrollWheel(with: #require(verticalScrollEvent(delta: 1)))
        try scrollView.scrollWheel(with: #require(verticalScrollEvent(delta: -1)))

        #expect(directions == [.next, .previous])
    }

    @MainActor
    @Test func verticalSwipeNeverChangesTheSelectedFile() throws {
        let scrollView = makeScrollView()
        var directions: [NavigationDirection] = []
        scrollView.navigateHorizontally = { directions.append($0) }

        try scrollView.scrollWheel(with: #require(verticalScrollEvent(delta: 1)))

        #expect(directions.isEmpty)
    }

    @MainActor
    @Test func fileAndPageSwipeSettingsAreIndependent() throws {
        let scrollView = makeScrollView()
        var fileDirections: [NavigationDirection] = []
        var pageDirections: [NavigationDirection] = []
        scrollView.navigateHorizontally = { fileDirections.append($0) }
        scrollView.navigatePagesVertically = { pageDirections.append($0) }

        scrollView.horizontalNavigationEnabled = false
        try scrollView.scrollWheel(with: #require(horizontalScrollEvent(delta: 1)))
        try scrollView.scrollWheel(with: #require(verticalScrollEvent(delta: 1)))
        #expect(fileDirections.isEmpty)
        #expect(pageDirections == [.next])

        scrollView.horizontalNavigationEnabled = true
        scrollView.verticalPageNavigationEnabled = false
        try scrollView.scrollWheel(with: #require(horizontalScrollEvent(delta: -1)))
        try scrollView.scrollWheel(with: #require(verticalScrollEvent(delta: -1)))
        #expect(fileDirections == [.previous])
        #expect(pageDirections == [.next])
    }

    @MainActor
    @Test func detailZoomPansInsteadOfChangingDocumentPages() throws {
        let scrollView = makeScrollView()
        var directions: [NavigationDirection] = []
        scrollView.navigatePagesVertically = { directions.append($0) }
        scrollView.changeMagnification(by: 1.25)

        try scrollView.scrollWheel(with: #require(preciseScrollEvent(
            horizontalDelta: 0,
            verticalDelta: 10
        )))

        #expect(directions.isEmpty)
    }

    @MainActor
    @Test func zoomedDocumentStillPagesAlongAnAxisThatFitsTheViewport() throws {
        let scrollView = makeScrollView(
            imageSize: CGSize(width: 600, height: 300),
            viewportSize: CGSize(width: 600, height: 400)
        )
        var pageDirections: [NavigationDirection] = []
        var fileDirections: [NavigationDirection] = []
        scrollView.navigatePagesVertically = { pageDirections.append($0) }
        scrollView.navigateHorizontally = { fileDirections.append($0) }
        scrollView.changeMagnification(by: 1.25)

        #expect(scrollView.allowsScrollPanning)
        #expect(scrollView.documentVisibleRect.height >= scrollView.imagePointSize.height)
        try scrollView.scrollWheel(with: #require(preciseScrollEvent(
            horizontalDelta: 0,
            verticalDelta: 60
        )))
        try scrollView.scrollWheel(with: #require(preciseScrollEvent(
            horizontalDelta: 10,
            verticalDelta: 0
        )))

        #expect(pageDirections == [.next])
        #expect(fileDirections.isEmpty)
    }

    @MainActor
    @Test func zoomInReversesCanvasZoomStepByStepBeforeGrowingTheWindow() {
        let scrollView = makeScrollView()
        let fittedMagnification = scrollView.magnification
        scrollView.changeMagnification(by: 0.8)
        scrollView.changeMagnification(by: 0.8)
        let shrunkenMagnification = scrollView.magnification
        var resizeFactors: [CGFloat] = []
        var magnificationWhenResizing: CGFloat?
        scrollView.windowScaler = viewerWindowScalerFixture { factor in
            resizeFactors.append(factor)
            magnificationWhenResizing = scrollView.magnification
            return CGSize(width: 750, height: 500)
        }

        scrollView.zoom(by: 1.25)

        #expect(resizeFactors.isEmpty)
        #expect(abs(scrollView.magnification - shrunkenMagnification * 1.25) < 0.001)
        #expect(scrollView.magnification < fittedMagnification)

        scrollView.zoom(by: 1.25)

        #expect(resizeFactors.isEmpty)
        #expect(abs(scrollView.magnification - fittedMagnification) < 0.001)

        scrollView.zoom(by: 1.25)

        #expect(resizeFactors == [1.25])
        #expect(abs((magnificationWhenResizing ?? 0) - fittedMagnification) < 0.001)
        #expect(abs(scrollView.magnification - fittedMagnification * 1.25) < 0.001)
    }

    @MainActor
    @Test func zoomOutReversesDetailBeforeShrinkingTheWindow() {
        let scrollView = makeScrollView()
        let fittedMagnification = scrollView.magnification
        scrollView.changeMagnification(by: 1.25)
        var resizeFactors: [CGFloat] = []
        scrollView.windowScaler = viewerWindowScalerFixture { factor in
            resizeFactors.append(factor)
            return CGSize(width: 480, height: 320)
        }

        scrollView.zoom(by: 0.8)

        #expect(resizeFactors.isEmpty)
        #expect(abs(scrollView.magnification - fittedMagnification) < 0.001)

        scrollView.zoom(by: 0.8)

        #expect(resizeFactors == [0.8])
        #expect(abs(scrollView.magnification - fittedMagnification * 0.8) < 0.001)
    }

    @MainActor
    @Test func zoomOutStopsAtTheMinimumWindowInsteadOfDetachingTheCanvas() {
        let scrollView = makeScrollView()
        let fittedMagnification = scrollView.magnification
        scrollView.windowScaler = .inert

        scrollView.zoom(by: 0.8)

        #expect(abs(scrollView.magnification - fittedMagnification) < 0.001)
        #expect(!scrollView.allowsScrollPanning)
    }

    @MainActor
    @Test func rapidZoomRoundTripUsesTheAchievedViewportBeforeLayoutCatchesUp() {
        let imageSize = CGSize(width: 595, height: 842)
        let scrollView = makeScrollView(imageSize: imageSize, viewportSize: imageSize)
        var resizeFactors: [CGFloat] = []
        scrollView.windowScaler = viewerWindowScalerFixture { factor in
            resizeFactors.append(factor)
            return factor > 1
                ? CGSize(width: 744, height: 1000)
                : imageSize
        }

        scrollView.zoom(by: 1.25)
        scrollView.zoom(by: 0.8)

        #expect(resizeFactors == [1.25, 0.8])
        #expect(abs(scrollView.magnification - 1) < 0.001)
    }

    @MainActor
    @Test func zoomRoundTripRestoresFittedLayoutTracking() {
        let imageSize = CGSize(width: 600, height: 400)
        let scrollView = makeScrollView(imageSize: imageSize, viewportSize: imageSize)
        scrollView.windowScaler = viewerWindowScalerFixture { factor in
            factor > 1
                ? CGSize(width: 750, height: 500)
                : imageSize
        }

        scrollView.zoom(by: 1.25)
        scrollView.layout()
        #expect(abs(scrollView.magnification - 1.25) < 0.001)

        scrollView.zoom(by: 0.8)
        scrollView.layout()
        scrollView.frame.size = CGSize(width: 300, height: 200)
        scrollView.contentView.frame = scrollView.bounds
        scrollView.layout()

        #expect(abs(scrollView.magnification - 0.5) < 0.001)
    }

    @MainActor
    @Test func actualSizeToggleReturnsToTheFittedCanvas() {
        let scrollView = makeScrollView(imageSize: CGSize(width: 1200, height: 800))
        let fittedMagnification = scrollView.magnification

        scrollView.toggleActualSize()
        #expect(scrollView.magnification == 1)

        scrollView.toggleActualSize()
        #expect(scrollView.magnification == fittedMagnification)
    }

    @MainActor
    @Test func fitRemovesVisibleDriftFromStronglyUpscaledImages() {
        let scrollView = makeScrollView(
            imageSize: CGSize(width: 10, height: 10),
            viewportSize: CGSize(width: 360, height: 360)
        )
        let fittedMagnification = scrollView.magnification
        scrollView.changeMagnification(by: 1.002)

        scrollView.fitImage()

        #expect(abs(scrollView.magnification - fittedMagnification) < 0.001)
    }

    @MainActor
    @Test func vectorExecutorResizesTheNativeSurfaceInsteadOfScalingAWebKitTexture() {
        let imageSize = CGSize(width: 600, height: 400)
        let scrollView = ImageCanvasScrollView(
            frame: CGRect(origin: .zero, size: imageSize)
        )
        scrollView.contentScalingMode = .documentResize
        let documentView = NSView(frame: CGRect(origin: .zero, size: imageSize))
        scrollView.documentView = documentView
        scrollView.updateImagePointSize(imageSize)
        scrollView.layoutSubtreeIfNeeded()
        scrollView.fitImage()

        scrollView.changeMagnification(by: 1.5)

        #expect(scrollView.magnification == 1)
        #expect(abs(scrollView.presentationMagnification - 1.5) < 0.001)
        #expect(documentView.frame.size == CGSize(width: 900, height: 600))
        #expect(scrollView.allowsScrollPanning)

        scrollView.fitImage()
        #expect(scrollView.magnification == 1)
        #expect(abs(scrollView.presentationMagnification - 1) < 0.001)
        #expect(documentView.frame.size == imageSize)
        #expect(!scrollView.allowsScrollPanning)
    }

    @MainActor
    private func makeScrollView(
        imageSize: CGSize = CGSize(width: 600, height: 400),
        viewportSize: CGSize = CGSize(width: 600, height: 400)
    ) -> ImageCanvasScrollView {
        let scrollView = ImageCanvasScrollView(frame: CGRect(origin: .zero, size: viewportSize))
        scrollView.documentView = CanvasImageView(frame: CGRect(origin: .zero, size: imageSize))
        scrollView.imagePointSize = imageSize
        scrollView.layoutSubtreeIfNeeded()
        scrollView.fitImage()
        return scrollView
    }

    @MainActor
    private func horizontalScrollEvent(delta: Int32) -> NSEvent? {
        guard let event = CGEvent(
            scrollWheelEvent2Source: nil,
            units: .line,
            wheelCount: 2,
            wheel1: 0,
            wheel2: delta,
            wheel3: 0
        ) else { return nil }
        return NSEvent(cgEvent: event)
    }

    @MainActor
    private func verticalScrollEvent(delta: Int32) -> NSEvent? {
        guard let event = CGEvent(
            scrollWheelEvent2Source: nil,
            units: .line,
            wheelCount: 1,
            wheel1: delta,
            wheel2: 0,
            wheel3: 0
        ) else { return nil }
        return NSEvent(cgEvent: event)
    }
}

@MainActor
private final class WindowTargetSpyView: NSView, ImageCanvasWindowTargetResponding {
    private(set) var surfaceDeformationStates: [Bool] = []

    func imageCanvasWindowTargetDidChange(isActive: Bool) {
        surfaceDeformationStates.append(isActive)
    }
}

extension ImageCanvasScrollViewTests {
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

        #expect(documentView.surfaceDeformationStates.isEmpty)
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
    private func preciseScrollEvent(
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
        return NSEvent(cgEvent: event)
    }
}
