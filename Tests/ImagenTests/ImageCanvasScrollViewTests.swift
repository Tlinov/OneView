import AppKit
@testable import Imagen
import Testing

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
    @Test func singleMediaCanvasDoesNotRubberBandAtItsEdges() {
        let scrollView = ImageCanvasScrollView()

        #expect(scrollView.horizontalScrollElasticity == .none)
        #expect(scrollView.verticalScrollElasticity == .none)
        #expect(scrollView.allowsMagnification)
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
        try scrollView.scrollWheel(with: #require(horizontalScrollEvent(delta: -1)))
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
    @Test func detailZoomPansInsteadOfChangingDocumentPages() throws {
        let scrollView = makeScrollView()
        var directions: [NavigationDirection] = []
        scrollView.navigatePagesVertically = { directions.append($0) }
        scrollView.changeMagnification(by: 1.25)

        try scrollView.scrollWheel(with: #require(verticalScrollEvent(delta: 1)))

        #expect(directions.isEmpty)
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
        scrollView.resizeWindow = { factor in
            resizeFactors.append(factor)
            magnificationWhenResizing = scrollView.magnification
            return true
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
        #expect(abs((magnificationWhenResizing ?? 0) - fittedMagnification * 1.25) < 0.001)
        #expect(abs(scrollView.magnification - fittedMagnification * 1.25) < 0.001)
    }

    @MainActor
    @Test func zoomOutRestoresAnEnlargedCanvasBeforeShrinkingTheWindow() {
        let scrollView = makeScrollView()
        let fittedMagnification = scrollView.magnification
        scrollView.changeMagnification(by: 1.25)
        var resizeFactors: [CGFloat] = []
        scrollView.resizeWindow = { factor in
            resizeFactors.append(factor)
            return true
        }

        scrollView.zoom(by: 0.8)

        #expect(resizeFactors.isEmpty)
        #expect(abs(scrollView.magnification - fittedMagnification) < 0.001)

        scrollView.zoom(by: 0.8)

        #expect(resizeFactors == [0.8])
    }

    @MainActor
    @Test func zoomOutStopsAtTheMinimumWindowInsteadOfDetachingTheCanvas() {
        let scrollView = makeScrollView()
        let fittedMagnification = scrollView.magnification
        scrollView.resizeWindow = { _ in false }

        scrollView.zoom(by: 0.8)

        #expect(abs(scrollView.magnification - fittedMagnification) < 0.001)
        #expect(!scrollView.allowsScrollPanning)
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
    @Test func backingPropertyChangesRepublishTheCurrentMagnification() {
        let scrollView = makeScrollView()
        scrollView.changeMagnification(by: 1.5)
        var reportedMagnification: CGFloat?
        scrollView.magnificationChanged = { reportedMagnification = $0 }

        scrollView.viewDidChangeBackingProperties()

        #expect(reportedMagnification == scrollView.magnification)
    }

    @MainActor
    private func makeScrollView(imageSize: CGSize = CGSize(width: 600, height: 400)) -> ImageCanvasScrollView {
        let scrollView = ImageCanvasScrollView(frame: CGRect(x: 0, y: 0, width: 600, height: 400))
        scrollView.documentView = NSView(frame: CGRect(origin: .zero, size: imageSize))
        scrollView.imagePointSize = imageSize
        scrollView.layoutSubtreeIfNeeded()
        scrollView.fitImage()
        return scrollView
    }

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
