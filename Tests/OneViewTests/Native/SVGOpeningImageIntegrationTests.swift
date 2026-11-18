import AppKit
import Foundation
@testable import OneView
import Testing
@preconcurrency import WebKit

extension SVGPresentationIntegrationTests {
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
        let initialCanvas = try await first.canvasView.renderingView.evaluateJavaScript(
            "window.__oneviewOpeningImage?.canvas?.width"
        )
        #expect(initialCanvas as? Int == 900)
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
