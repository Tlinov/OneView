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
    @Test func hdrFrameUnlocksTheLayerDynamicRange() async throws {
        let hdrURL = try HDRSampleImage.makeTemporaryPQHEIC()
        defer { try? FileManager.default.removeItem(at: hdrURL) }
        let hdr = try await ImageIOImageDecoder().decode(hdrURL, frameIndex: 0, maxPixelSize: 96)
        let (_, imageView) = makeCanvas()

        imageView.displayedImage = hdr.image
        #expect(imageView.layer?.preferredDynamicRange == .automatic)

        imageView.displayedImage = try sdrImage()
        #expect(imageView.layer?.preferredDynamicRange == .standard)
    }

    @MainActor
    @Test func copyPutsTheVisibleFrameAndItsFileOnThePasteboard() throws {
        let (_, imageView) = makeCanvas()
        imageView.displayedImage = try sdrImage()
        imageView.assetURL = URL(fileURLWithPath: "/tmp/imagen-copy-source.png")
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("imagen-copy-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }

        imageView.copyContent(to: pasteboard)

        #expect(pasteboard.canReadObject(forClasses: [NSImage.self], options: [:]))
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [:]) as? [URL]
        #expect(urls == [URL(fileURLWithPath: "/tmp/imagen-copy-source.png")])
    }

    private func sdrImage() throws -> CGImage {
        let context = try #require(CGContext(
            data: nil,
            width: 40,
            height: 24,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(NSColor.systemBrown.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 40, height: 24))
        return try #require(context.makeImage())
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
