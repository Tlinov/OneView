import AppKit
import Foundation
@testable import OneView
import Testing
@preconcurrency import WebKit

extension SVGPresentationIntegrationTests {
    @MainActor
    @Test func filteredImageResolvesFineStripesAtTheZoomedVectorScale() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).svg")
        defer { try? FileManager.default.removeItem(at: file) }
        let source = try stripedSVG(at: file)
        let cacheDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: cacheDirectory) }
        let presentation = SVGPresentationController(
            source: source, autoplay: false, openingImageCache: SVGOpeningImageCache(directory: cacheDirectory)
        )
        let window = mountedWindow(for: presentation)
        defer {
            presentation.invalidate()
            window.orderOut(nil)
        }
        try await presentation.prepare()
        presentation.revealFullDetail()
        let canvas = presentation.canvasView
        try await waitUntil("scalable image mounted before zoom") {
            let ready = try? await canvas.renderingView.evaluateJavaScript(
                "window.__oneviewOpeningImage?.layer?.firstElementChild?.localName === 'img'"
            )
            return ready as? Bool == true
        }
        canvas.frame.size = CGSize(width: 1280, height: 960)
        canvas.layoutSubtreeIfNeeded()
        canvas.imageCanvasSetMagnification(2, centeredAt: .zero)
        let webView = canvas.renderingView
        let cover = try #require(canvas.subviews.compactMap { $0 as? NSImageView }.first)
        #expect(cover.frame == canvas.bounds && webView.alphaValue == 0)
        #expect(abs(canvas.intendedMagnification - 2) < 0.001)
        try await expectDisplayedStripes(in: canvas, window: window)
        let pattern = try await presentation.evaluateInSVGDocument("document.querySelector('pattern').id")
        #expect(pattern as? String == "lines")
        _ = try await presentation.evaluateInSVGDocument("""
        const root = document.documentElement;
        const wash = document.createElementNS(root.namespaceURI, 'rect');
        wash.setAttribute('width', '100%'); wash.setAttribute('height', '100%');
        wash.setAttribute('fill', '#3399ff'); wash.setAttribute('opacity', '.5');
        root.replaceChildren(wash);
        """)
        try await waitUntil("the displayed region preserves edited color and transparency") {
            guard let view = canvas.subviews.compactMap({ $0 as? NSImageView }).first,
                  let image = view.image?.cgImage(forProposedRect: nil, context: nil, hints: nil),
                  let pixel = NSBitmapImageRep(cgImage: image).colorAt(x: 10, y: 10)?.usingColorSpace(.sRGB)
            else { return false }
            return abs(pixel.alphaComponent - 0.5) < 0.02 && abs(pixel.blueComponent - 1) < 0.02
        }
    }

    @MainActor
    @Test func cachedOpeningKeepsItsCoverUntilTheLatestZoomFrameIsPainted() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).svg")
        defer { try? FileManager.default.removeItem(at: file) }
        let source = try stripedSVG(at: file)
        let preview = NSImage(size: CGSize(width: 16, height: 12), flipped: false) { rect in
            NSColor.orange.setFill()
            rect.fill()
            return true
        }
        let cached = try #require(preview.cgImage(forProposedRect: nil, context: nil, hints: nil))
        var requestedSizes: [CGSize] = []
        let probe = WebKitFrameProbe(snapshotStarter: { webView, configuration, complete in
            requestedSizes.append(configuration.rect.size)
            webView.takeSnapshot(with: configuration) { image, error in
                guard let image, let canvas = webView.superview as? SVGCanvasView else {
                    complete(.failure(error ?? PresentationPreparationError.renderingFailed))
                    return
                }
                #expect(canvas.showsOpeningImage && webView.alphaValue == 0)
                if requestedSizes.count == 1 {
                    for scale: CGFloat in [1.5, 2] {
                        canvas.frame.size = CGSize(width: 640 * scale, height: 480 * scale)
                        canvas.layoutSubtreeIfNeeded()
                        canvas.imageCanvasSetMagnification(scale, centeredAt: .zero)
                    }
                }
                complete(.success(image))
            }
        })
        let presentation = SVGPresentationController(
            source: source, autoplay: false, frameProbe: probe, openingImage: cached
        )
        let window = mountedWindow(for: presentation)
        defer {
            presentation.invalidate()
            window.orderOut(nil)
        }
        let canvas = presentation.canvasView
        canvas.frame.size = CGSize(width: 320, height: 240)
        canvas.layoutSubtreeIfNeeded()
        canvas.imageCanvasSetMagnification(0.5, centeredAt: .zero)
        try await presentation.prepare()
        presentation.revealFullDetail()
        _ = try await presentation.runtimeState()

        #expect(requestedSizes == [CGSize(width: 320, height: 240)])
        #expect(!canvas.showsOpeningImage && canvas.staticDrawing.presentsZoom)
        try await expectDisplayedStripes(in: canvas, window: window)
    }

    @MainActor
    private func expectDisplayedStripes(in canvas: SVGCanvasView, window: NSWindow) async throws {
        try await waitUntil("the displayed image resolves the authored stripes at the latest scale") {
            guard let view = canvas.subviews.compactMap({ $0 as? NSImageView }).first,
                  view.frame == canvas.visibleRect.intersection(canvas.bounds),
                  let image = view.image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
            else { return false }
            let density = CGFloat(image.width) / view.frame.width
            guard abs(density - window.backingScaleFactor) < 0.02,
                  let patch = image.cropping(to: CGRect(
                      x: 16 * density, y: 24 * density, width: 128 * density, height: density
                  ))
            else { return false }
            guard let stripe = try? Self.pixelValues(in: patch) else { return false }
            let transitions = zip(stripe, stripe.dropFirst()).count { ($0.0 > 0.5) != ($0.1 > 0.5) }
            return (63 ... 65).contains(transitions) && (stripe.max() ?? 0) - (stripe.min() ?? 1) > 0.9
        }
    }

    private func stripedSVG(at file: URL) throws -> SVGPreparedSource {
        let drawing = """
        <svg xmlns="http://www.w3.org/2000/svg" width="640" height="480">
          <defs><filter id="texture"><feTurbulence baseFrequency=".1"/></filter>
            <pattern id="lines" width="2" height="2" patternUnits="userSpaceOnUse">
              <rect width="1" height="2"/>
            </pattern>
          </defs>
          <rect width="640" height="480" fill="white"/>
          <rect width="640" height="480" fill="url(#lines)"/>
          <rect x="300" width="20" height="20" filter="url(#texture)"/>
        </svg>
        """
        try Data(drawing.utf8).write(to: file)
        return try SVGPreparedSourceLoader.loadSynchronously(file)
    }

    @MainActor
    private static func pixelValues(in image: CGImage) throws -> [CGFloat] {
        let pixels = NSBitmapImageRep(cgImage: image)
        return try (0 ..< pixels.pixelsWide).map { column in
            let color = try #require(pixels.colorAt(x: column, y: pixels.pixelsHigh / 2)?.usingColorSpace(.sRGB))
            return color.redComponent
        }
    }

    @MainActor
    @Test func texturedDrawingHandsOffToItsOriginalVectorOnFirstAndCachedOpen() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("texture.svg")
        let drawing = """
        <svg xmlns="http://www.w3.org/2000/svg" width="900" height="600" viewBox="10 20 450 300">
          <defs><filter id="noise"><feTurbulence baseFrequency=".1"/></filter></defs>
          <rect x="25" y="25" width="20" height="20" filter="url(#noise)"/>
          <rect id="ink" x="120" y="95" width="225" height="150" fill="#3399ff" opacity=".5"/>
        </svg>
        """
        try Data(drawing.utf8).write(to: file)
        let source = try SVGPreparedSourceLoader.loadSynchronously(file)
        #expect(source.usesOpeningImage)
        let cache = SVGOpeningImageCache(directory: directory.appendingPathComponent("frames"))
        let key = SVGOpeningImage.cacheKey(for: source)
        let first = SVGPresentationController(source: source, autoplay: false, openingImageCache: cache)
        let firstWindow = mountedWindow(for: first)
        defer {
            first.invalidate()
            firstWindow.orderOut(nil)
        }
        try await first.prepare()
        let vectorImageWidth = try await first.canvasView.renderingView.evaluateJavaScript(
            "window.__oneviewOpeningImage?.image?.naturalWidth"
        )
        #expect(vectorImageWidth as? Int == 900)
        first.revealFullDetail()
        try await waitUntil("painted opening image saved") { await cache.image(for: key) != nil }
        let image = try #require(await cache.image(for: key))
        #expect(image.width == 900 && image.height == 600)
        let pixels = NSBitmapImageRep(cgImage: image)
        let ink = try #require(pixels.colorAt(x: 450, y: 300)?.usingColorSpace(.sRGB))
        #expect(abs(ink.blueComponent - 1) < 0.02 && abs(ink.alphaComponent - 0.5) < 0.02)
        #expect(pixels.colorAt(x: 850, y: 500)?.alphaComponent == 0)

        let reopened = SVGPresentationController(
            source: source, autoplay: true, openingImage: image, openingImageCache: cache
        )
        let reopenedWindow = mountedWindow(for: reopened)
        defer {
            reopened.invalidate()
            reopenedWindow.orderOut(nil)
        }
        try await reopened.prepare()
        #expect(reopened.canvasView.showsOpeningImage)
        #expect(reopened.canvasView.renderingView.url == nil)
        reopened.revealFullDetail()
        try await waitUntil("original WebKit drawing visible") { !reopened.canvasView.showsOpeningImage }
        let inkWidth = try await reopened.evaluateInSVGDocument("document.getElementById('ink').getBBox().width")
        #expect(inkWidth as? Double == 225)
        #expect(reopened.canvasView.renderingView.alphaValue == 1)
        try Data(drawing.replacingOccurrences(of: "#3399ff", with: "#ff6633").utf8).write(to: file)
        let changed = try SVGPreparedSourceLoader.loadSynchronously(file)
        #expect(await cache.image(for: SVGOpeningImage.cacheKey(for: changed)) == nil)
    }
}
