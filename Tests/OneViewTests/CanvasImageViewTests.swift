import AppKit
@testable import OneView
import Testing

@Suite(.serialized)
struct CanvasImageViewTests {
    @MainActor
    @Test func singleClickIsReportedByTheImageSurface() {
        let (_, imageView) = makeCanvas()
        var clickCount = 0
        imageView.singleClick = { clickCount += 1 }

        imageView.performClickAction(count: 1)

        #expect(clickCount == 1)
    }

    @MainActor
    @Test func imageHandsTheOriginalPressToNativeWindowDragAndSeparatesClicks() throws {
        let (scrollView, imageView) = makeCanvas()
        var dragEvents: [NSEvent] = []
        imageView.performWindowDrag = { dragEvents.append($0) }
        let clickRecognizers = imageView.gestureRecognizers.compactMap {
            $0 as? NSClickGestureRecognizer
        }
        let singleClick = try #require(clickRecognizers.first {
            $0.numberOfClicksRequired == 1
        })
        let doubleClick = try #require(clickRecognizers.first {
            $0.numberOfClicksRequired == 2
        })
        let mouseDown = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: CGPoint(x: 100, y: 100),
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 0
        ))

        imageView.mouseDown(with: mouseDown)

        #expect(imageView.mouseDownCanMoveWindow)
        #expect(scrollView.mouseDownCanMoveWindow)
        #expect(scrollView.contentView.mouseDownCanMoveWindow)
        #expect(dragEvents.count == 1)
        #expect(dragEvents.first === mouseDown)
        #expect(clickRecognizers.map(\.numberOfClicksRequired).sorted() == [1, 2])
        #expect(clickRecognizers.allSatisfy { !$0.delaysPrimaryMouseButtonEvents })
        #expect(imageView.gestureRecognizer(singleClick, shouldRequireFailureOf: doubleClick))
        #expect(!imageView.gestureRecognizer(doubleClick, shouldRequireFailureOf: singleClick))
    }

    @MainActor
    @Test func doubleClickKeepsItsActualSizeBehavior() {
        let (scrollView, imageView) = makeCanvas()
        scrollView.imagePointSize = imageView.frame.size
        scrollView.fitImage()
        #expect(scrollView.magnification < 1)
        var clickCount = 0
        imageView.singleClick = { clickCount += 1 }

        imageView.performClickAction(count: 2)

        #expect(abs(scrollView.magnification - 1) < 0.001)
        #expect(clickCount == 0)
    }

    @MainActor
    @Test func hdrFrameUnlocksTheLayerDynamicRange() async throws {
        let hdrURL = try HDRSampleImage.makeTemporaryPQHEIC()
        defer { try? FileManager.default.removeItem(at: hdrURL) }
        let hdr = try await ImageIORasterDecoder().decode(hdrURL, frameIndex: 0, maxPixelSize: 96)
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
        imageView.assetURL = URL(fileURLWithPath: "/tmp/oneview-copy-source.png")
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("oneview-copy-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }

        imageView.copyContent(to: pasteboard)

        #expect(pasteboard.canReadObject(forClasses: [NSImage.self], options: [:]))
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [:]) as? [URL]
        #expect(urls == [URL(fileURLWithPath: "/tmp/oneview-copy-source.png")])
    }

    @MainActor
    @Test func copyKeepsTheSourceSizeWhileTheWindowStretchesTheCanvas() throws {
        let (scrollView, imageView) = makeCanvas()
        scrollView.imagePointSize = CGSize(width: 400, height: 300)
        imageView.frame.size = CGSize(width: 900, height: 200)
        imageView.displayedImage = try sdrImage()
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("oneview-copy-size-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }

        imageView.copyContent(to: pasteboard)

        let images = pasteboard.readObjects(forClasses: [NSImage.self]) as? [NSImage]
        #expect(try #require(images?.first).size == scrollView.imagePointSize)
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
}
