import AppKit
import Combine
@testable import Imagen
import SwiftUI
import Testing

struct ViewerDocumentNavigationIntegrationTests {
    @MainActor
    @Test func verticalSwipeAdvancesAZoomedRealPDFWhenItsVerticalAxisFits() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("imagen-vertical-pages-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        try makePDF(at: url)

        let viewer = ViewerModel()
        viewer.open(url)
        try await waitUntil("the first PDF page") {
            guard case let .presented(_, .raster(raster)) = viewer.state else { return false }
            return raster.frame.isPaginated
        }
        let initialRenderSize = try #require(viewer.readyImageMaximumPixelSize)
        let (window, scrollView) = try await makeViewerWindow(for: viewer)
        defer { window.orderOut(nil) }
        let fittedMagnification = scrollView.magnification
        scrollView.changeMagnification(by: 1.25)
        let readingMagnification = scrollView.magnification
        #expect(scrollView.magnification > fittedMagnification)
        #expect(scrollView.allowsScrollPanning)
        #expect(scrollView.documentVisibleRect.height >= scrollView.imagePointSize.height)
        try scrollView.scrollWheel(with: #require(verticalScrollEvent(delta: 1)))
        try await waitUntil("the vertically selected PDF page on the hosted canvas") {
            guard case let .presented(_, .raster(raster)) = viewer.state,
                  raster.frame.frameIndex == 1,
                  let imageView = scrollView.documentView as? CanvasImageView
            else { return false }
            return imageView.displayedImage === raster.frame.image
        }
        #expect(abs(scrollView.magnification - readingMagnification) < 0.001)

        #expect(viewer.frameIndex == 1)
        guard case let .presented(asset, .raster(raster)) = viewer.state else {
            Issue.record("Viewer did not keep the PDF ready after page navigation")
            return
        }
        let decoded = raster.frame
        #expect(asset.url == url)
        #expect(initialRenderSize == ImageRenderPolicy.prefetchMaxPixelSize)
        #expect(max(decoded.image.width, decoded.image.height) >= 1024)

        viewer.showPreviousFrame()
        try await waitUntil("the previous PDF page") { viewer.readyFrameIndex == 0 }
        #expect(try #require(viewer.readyImageMaximumPixelSize) >= 1024)
    }

    @MainActor
    @Test func documentPagePreviewsStayThumbnailSized() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("imagen-page-previews-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        try makePDF(at: url)

        let viewer = ViewerModel()
        viewer.open(url)
        try await waitUntil("the PDF page preview asset") { viewer.readyAsset != nil }

        let asset = try #require(viewer.readyAsset)
        let preview = await viewer.documentPagePreviews.image(
            for: asset,
            at: 1,
            maxPixelSize: 160
        )
        let image = try #require(preview)
        #expect(max(image.width, image.height) <= 160)
    }

    @MainActor
    @Test func zoomedPDFNavigatesAfterTheViewportReachesItsPageEdge() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("imagen-edge-pages-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        try makePDF(
            at: url,
            mediaBox: CGRect(x: 0, y: 0, width: 300, height: 600)
        )

        let viewer = ViewerModel()
        viewer.open(url)
        try await waitUntil("the first portrait PDF page") { viewer.readyFrameIndex == 0 }
        let (window, scrollView) = try await makeViewerWindow(for: viewer)
        defer { window.orderOut(nil) }
        scrollView.changeMagnification(by: 2)
        let readingMagnification = scrollView.magnification
        var edgeBounds = scrollView.contentView.bounds
        edgeBounds.origin.y = 0
        let constrainedEdge = scrollView.contentView.constrainBoundsRect(edgeBounds)
        scrollView.contentView.scroll(to: constrainedEdge.origin)
        scrollView.reflectScrolledClipView(scrollView.contentView)
        let edgeOrigin = scrollView.contentView.bounds.origin

        try scrollView.scrollWheel(with: #require(preciseVerticalScrollEvent(
            delta: 30,
            phase: .began
        )))
        try scrollView.scrollWheel(with: #require(preciseVerticalScrollEvent(
            delta: 30,
            phase: .changed
        )))

        #expect(abs(scrollView.contentView.bounds.origin.x - edgeOrigin.x) < 1e-8)
        #expect(abs(scrollView.contentView.bounds.origin.y - edgeOrigin.y) < 1e-8)
        try await waitUntil("the PDF page presented beyond the zoomed edge") {
            guard case let .presented(_, .raster(raster)) = viewer.state,
                  raster.frame.frameIndex == 1,
                  let imageView = scrollView.documentView as? CanvasImageView
            else { return false }
            return imageView.displayedImage === raster.frame.image
        }
        #expect(abs(scrollView.magnification - readingMagnification) < 0.001)
        #expect(viewer.frameIndex == 1)
    }

    @MainActor
    @Test func equalSizedPDFPagesReplaceTheCanvasWithoutMovingTheWindow() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("imagen-stable-pages-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        try makePDF(at: url)

        let viewer = ViewerModel()
        viewer.open(url)
        try await waitUntil("the first stable PDF page") { viewer.readyFrameIndex == 0 }
        let (window, scrollView) = try await makeViewerWindow(for: viewer)
        defer { window.orderOut(nil) }
        let sizer = ViewerPresentationGeometryController()
        let display = ViewerDisplayContext(
            visibleFrame: CGRect(x: 0, y: 25, width: 1600, height: 1000),
            backingScale: 1
        )
        guard case let .presented(asset, .raster(raster)) = viewer.state else {
            Issue.record("Viewer did not expose the initial PDF presentation")
            return
        }
        let decoded = raster.frame
        sizer.fit(
            window: window,
            assetID: asset.id,
            sourceGeometry: decoded.sourceGeometry,
            display: display
        )
        _ = sizer.zoom(window: window, factor: 1.25, display: display)
        let zoomedFrame = window.frame
        let observation = viewer.$state.sink { state in
            guard case let .presented(asset, .raster(raster)) = state else { return }
            sizer.fit(
                window: window,
                assetID: asset.id,
                sourceGeometry: raster.frame.sourceGeometry,
                display: display
            )
        }
        defer { observation.cancel() }

        viewer.showNextFrame()
        try await waitUntil("the replacement PDF page") { viewer.readyFrameIndex == 1 }
        try await waitUntil("the replacement canvas fit") { isFitted(scrollView) }

        #expect(window.frame == zoomedFrame)
        #expect(viewer.frameIndex == 1)
    }

    @MainActor
    private func findScrollView(in view: NSView) -> ImageCanvasScrollView? {
        if let scrollView = view as? ImageCanvasScrollView { return scrollView }
        return view.subviews.lazy.compactMap(findScrollView).first
    }

    @MainActor
    private func makeViewerWindow(
        for viewer: ViewerModel
    ) async throws -> (NSWindow, ImageCanvasScrollView) {
        let rootView = ViewerScreen(
            viewer: viewer,
            controls: ViewerControls()
        )
        .environmentObject(viewer)
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.contentViewController = NSHostingController(rootView: rootView)
        window.orderFrontRegardless()
        try await Task.sleep(for: .milliseconds(30))
        window.contentView?.layoutSubtreeIfNeeded()

        let contentView = try #require(window.contentView)
        let scrollView = try #require(findScrollView(in: contentView))
        return (window, scrollView)
    }

    private func makePDF(
        at url: URL,
        mediaBox initialMediaBox: CGRect = CGRect(x: 0, y: 0, width: 400, height: 160)
    ) throws {
        let consumer = try #require(CGDataConsumer(url: url as CFURL))
        var mediaBox = initialMediaBox
        let context = try #require(CGContext(consumer: consumer, mediaBox: &mediaBox, nil))
        for gray in [0.2, 0.8] {
            context.beginPDFPage(nil)
            context.setFillColor(CGColor(gray: gray, alpha: 1))
            context.fill(mediaBox)
            context.endPDFPage()
        }
        context.closePDF()
    }

    @MainActor
    private func isFitted(_ scrollView: ImageCanvasScrollView) -> Bool {
        let expected = ImageDisplayGeometry.fittedMagnification(
            imageSize: scrollView.imagePointSize,
            viewport: scrollView.contentSize
        )
        return abs(scrollView.magnification - expected) < 0.001
    }

    @MainActor
    private func waitUntil(
        _ description: String,
        timeout: Duration = .seconds(1),
        _ condition: @escaping @MainActor () -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while !condition(), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        if !condition() {
            Issue.record("Timed out waiting for \(description)")
        }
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

    private func preciseVerticalScrollEvent(
        delta: Int32,
        phase: CGScrollPhase
    ) -> NSEvent? {
        guard let event = CGEvent(
            scrollWheelEvent2Source: nil,
            units: .pixel,
            wheelCount: 1,
            wheel1: delta,
            wheel2: 0,
            wheel3: 0
        ) else { return nil }
        event.setIntegerValueField(
            .scrollWheelEventScrollPhase,
            value: Int64(phase.rawValue)
        )
        return NSEvent(cgEvent: event)
    }
}

private extension ViewerModel {
    var readyAsset: ImageAsset? {
        guard case let .presented(asset, .raster(_)) = state else { return nil }
        return asset
    }

    var readyImageMaximumPixelSize: Int? {
        guard case let .presented(_, .raster(raster)) = state else { return nil }
        return max(raster.frame.image.width, raster.frame.image.height)
    }

    var readyFrameIndex: Int? {
        guard case let .presented(_, .raster(raster)) = state else { return nil }
        return raster.frame.frameIndex
    }
}
