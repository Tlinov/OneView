import AppKit
@testable import Imagen
import Testing

struct CanvasImageViewTests {
    @MainActor
    @Test func singleClickIsReportedByTheImageSurface() throws {
        let (_, imageView) = makeCanvas()
        var clickCount = 0
        imageView.singleClick = { clickCount += 1 }

        try imageView.mouseDown(with: #require(mouseEvent(type: .leftMouseDown, location: .zero)))
        try imageView.mouseUp(with: #require(mouseEvent(type: .leftMouseUp, location: .zero)))

        #expect(clickCount == 1)
    }

    @MainActor
    @Test func panningDoesNotReportAClick() throws {
        let (_, imageView) = makeCanvas()
        var clickCount = 0
        imageView.singleClick = { clickCount += 1 }

        try imageView.mouseDown(with: #require(mouseEvent(type: .leftMouseDown, location: .zero)))
        try imageView.mouseDragged(with: #require(mouseEvent(
            type: .leftMouseDragged,
            location: CGPoint(x: 20, y: 10)
        )))
        try imageView.mouseUp(with: #require(mouseEvent(
            type: .leftMouseUp,
            location: CGPoint(x: 20, y: 10)
        )))

        #expect(clickCount == 0)
    }

    @MainActor
    @Test func doubleClickKeepsItsActualSizeBehavior() throws {
        let (scrollView, imageView) = makeCanvas()
        scrollView.imagePointSize = imageView.frame.size
        scrollView.fitImage()
        #expect(scrollView.magnification < 1)
        var clickCount = 0
        imageView.singleClick = { clickCount += 1 }

        try imageView.mouseDown(with: #require(mouseEvent(
            type: .leftMouseDown,
            location: .zero,
            clickCount: 2
        )))
        try imageView.mouseUp(with: #require(mouseEvent(
            type: .leftMouseUp,
            location: .zero,
            clickCount: 2
        )))

        #expect(abs(scrollView.magnification - 1) < 0.001)
        #expect(clickCount == 0)
    }

    @MainActor
    private func makeCanvas() -> (ImageCanvasScrollView, CanvasImageView) {
        let scrollView = ImageCanvasScrollView(frame: CGRect(x: 0, y: 0, width: 200, height: 200))
        let imageView = CanvasImageView(frame: CGRect(x: 0, y: 0, width: 400, height: 400))
        scrollView.documentView = imageView
        return (scrollView, imageView)
    }

    private func mouseEvent(
        type: NSEvent.EventType,
        location: CGPoint,
        clickCount: Int = 1
    ) -> NSEvent? {
        NSEvent.mouseEvent(
            with: type,
            location: location,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            eventNumber: 0,
            clickCount: clickCount,
            pressure: 0
        )
    }
}
