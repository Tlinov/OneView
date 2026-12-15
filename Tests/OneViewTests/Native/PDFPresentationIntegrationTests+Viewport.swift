import AppKit
@testable import OneView
@testable import OneViewApplication
import PDFKit
import Testing

extension PDFPresentationIntegrationTests {
    @MainActor
    @Test func renderedZoomAndResizeKeepTheDocumentAnchorWithinOnePhysicalPixel() async throws {
        let url = try makeDocument()
        defer { try? FileManager.default.removeItem(at: url) }
        let presentation = try await loadPDFPresentation(url, pageIndex: 0)
        defer { presentation.invalidate() }
        PDFPresentationTestWindow.shared.host.mount(.pdf(presentation))
        try await presentation.prepare()
        let view = presentation.canvasView.pdfView
        let page = try #require(presentation.document.page(at: 0))
        presentation.setScale(3)
        let point = CGPoint(x: 188, y: 98)
        presentation.positionDocument(point: point, on: page, at: CGPoint(x: 300, y: 200))
        let before = try await renderedMark(view, page: page)
        let anchor = view.convert(point, from: page)
        let backing = view.window?.backingScaleFactor ?? 1
        let maximumError = ReleasePerformanceBudgets.shared.manifest.interaction.maximumAnchorErrorPhysicalPixels
        print("PDF anchor baseline: center=\(before.center), bounds=\(before.bounds), "
            + PDFRenderedSurfaceProbe.geometryDescription(view, page: page, point: point))
        for factor in [1.2, 1 / 1.2, 1.1, 1 / 1.1] {
            presentation.zoom(by: factor, at: anchor)
            let after = try await renderedMark(view, page: page)
            let projected = view.convert(point, from: page)
            let geometry = PDFRenderedSurfaceProbe.geometryDescription(view, page: page, point: point)
            print("PDF anchor factor \(factor): center=\(after.center), bounds=\(after.bounds), \(geometry)")
            #expect(Double(abs(after.center.x - before.center.x)) <= maximumError)
            #expect(Double(abs(after.center.y - before.center.y)) <= maximumError)
            #expect(Double(abs(projected.x - anchor.x) * backing) <= maximumError)
            #expect(Double(abs(projected.y - anchor.y) * backing) <= maximumError)
            let scale = view.scaleFactor
            view.layoutDocumentView()
            #expect(view.scaleFactor == scale)
        }
        let screenAnchor = try #require(view.window?.convertPoint(toScreen: view.convert(anchor, to: nil)))
        let scale = view.scaleFactor
        presentation.canvasView.setFrameSize(CGSize(width: 550, height: 360))
        let projected = try #require(view.window?.convertPoint(toScreen: view.convert(
            view.convert(point, from: page),
            to: nil
        )))
        #expect(Double(abs(projected.x - screenAnchor.x) * backing) <= maximumError)
        #expect(Double(abs(projected.y - screenAnchor.y) * backing) <= maximumError)
        #expect(view.scaleFactor == scale)
        _ = try await renderedMark(view, page: page)
    }

    @MainActor
    @Test func windowZoomAndDetailZoomUseOneGeometryTransaction() async throws {
        let url = try makeDocument()
        defer { try? FileManager.default.removeItem(at: url) }
        let presentation = try await loadPDFPresentation(url, pageIndex: 0)
        defer { presentation.invalidate() }
        PDFPresentationTestWindow.shared.host.mount(.pdf(presentation))
        try await presentation.prepare()
        let view = presentation.canvasView.pdfView
        let window = try #require(view.window)
        let frame = window.frame
        defer { window.setFrame(frame, display: true) }
        let geometry = ViewerPresentationGeometryController(preferences: OneViewPreferences())
        geometry.attach(to: window)
        geometry.fit(
            window: window,
            assetID: url,
            presentationSessionID: UUID(),
            browsingSessionID: UUID(),
            sourceGeometry: presentation.sourceGeometry
        )
        presentation.windowScaler = geometry.windowScaler
        presentation.fitWidth()
        let width = window.frame.width
        let scale = view.scaleFactor
        presentation.zoom(by: 1.1)
        #expect(window.frame.width > width)
        #expect(view.scaleFactor > scale)

        // A smaller current page changes its bounds, not the user's division
        // between window scale and detail scale. The next pinch still owns the
        // window, and returning to the wider page keeps the same zoom-out path.
        let beforePageChange = view.scaleFactor
        #expect(presentation.selectPage(at: 1))
        #expect(view.scaleFactor == beforePageChange)
        let narrowerPageWidth = window.frame.width
        presentation.zoom(by: 1.1)
        #expect(window.frame.width > narrowerPageWidth)
        #expect(view.scaleFactor > beforePageChange)
        #expect(presentation.selectPage(at: 0))
        let widerPageWidth = window.frame.width
        let widerPageScale = view.scaleFactor
        presentation.zoom(by: 0.9)
        #expect(window.frame.width < widerPageWidth)
        #expect(view.scaleFactor < widerPageScale)

        let grown = window.frame
        presentation.setScale(view.scaleFactor * 2)
        let detail = view.scaleFactor
        presentation.zoom(by: 0.9)
        #expect(window.frame == grown)
        #expect(view.scaleFactor < detail)
        #expect(view.scaleFactor > scale)
    }

    @MainActor
    @Test func scrollerlessNativeViewportKeepsPaintedContinuousScrollingAcrossLayoutAndMount() async throws {
        let url = try makeDocument()
        defer { try? FileManager.default.removeItem(at: url) }
        let presentation = try await loadPDFPresentation(url, pageIndex: 0)
        defer { presentation.invalidate() }
        let host = PDFPresentationTestWindow.shared.host
        host.mount(.pdf(presentation))
        try await presentation.prepare()
        let view = presentation.canvasView.pdfView
        let page = try #require(presentation.document.page(at: 0))
        try expectFullNativePDFViewport(view)
        let backing = view.window?.backingScaleFactor ?? 1
        let maximumError = ReleasePerformanceBudgets.shared.manifest.interaction.maximumAnchorErrorPhysicalPixels
        #expect(Double(abs(view.convert(page.bounds(for: .cropBox), from: page).width - view.bounds.width) * backing)
            <= maximumError)

        presentation.setScale(3)
        let point = CGPoint(x: 188, y: 98)
        presentation.positionDocument(point: point, on: page, at: CGPoint(x: view.bounds.midX, y: view.bounds.midY))
        let before = try await renderedMark(view, page: page)
        let scroll = try #require(view.nativeScrollView)
        let origin = scroll.contentView.bounds.origin
        let wheel = try nativeVerticalPDFScroll(delta: -24, phase: .began)
        #expect(view.routeScroll(wheel))
        scroll.scrollWheel(with: wheel)
        try await waitForPDFPreparation { scroll.contentView.bounds.origin != origin }
        let after = try await renderedMark(view, page: page)
        #expect(abs(after.center.y - before.center.y) > backing)
        let end = try nativeVerticalPDFScroll(delta: 0, phase: .ended)
        #expect(view.routeScroll(end))
        scroll.scrollWheel(with: end)
        try expectFullNativePDFViewport(view)

        presentation.zoom(by: 1.1, at: view.convert(point, from: page))
        try expectFullNativePDFViewport(view)
        presentation.canvasView.setFrameSize(CGSize(width: 550, height: 360))
        try expectFullNativePDFViewport(view)
        let receipt = PDFViewportLayoutReceipt()
        let token = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main
        ) { _ in
            MainActor.assumeIsolated { receipt.boundsChanges += 1 }
        }
        defer { NotificationCenter.default.removeObserver(token) }
        for _ in 0 ..< 4 {
            presentation.canvasView.setFrameSize(presentation.canvasView.frame.size)
        }
        #expect(receipt.boundsChanges == 0)
        #expect(presentation.selectPage(at: 1))
        view.layoutDocumentView()
        view.layoutSubtreeIfNeeded()
        try expectFullNativePDFViewport(view)
        host.mount(nil)
        host.mount(.pdf(presentation))
        view.layoutSubtreeIfNeeded()
        try expectFullNativePDFViewport(view)
    }

    @MainActor
    @Test func fitIntentRefitsAcrossSidebarResizeWhileActualSizePreservesFixedScale() async throws {
        let url = try makeDocument()
        defer { try? FileManager.default.removeItem(at: url) }
        let presentation = try await loadPDFPresentation(url, pageIndex: 0)
        defer { presentation.invalidate() }
        PDFPresentationTestWindow.shared.host.mount(.pdf(presentation))
        try await presentation.prepare()
        let view = presentation.canvasView.pdfView
        let pageWidth = presentation.sourceGeometry.size.width

        presentation.fitWidth()
        let fullWidthScale = view.scaleFactor
        #expect(abs(fullWidthScale - view.bounds.width / pageWidth) < 0.001)

        presentation.canvasView.setFrameSize(CGSize(width: 420, height: 400))
        #expect(abs(view.scaleFactor - 420 / pageWidth) < 0.001)

        presentation.showActualSize()
        #expect(abs(view.scaleFactor - 1.0) < 0.001)
        presentation.canvasView.setFrameSize(CGSize(width: 600, height: 400))
        #expect(abs(view.scaleFactor - 1.0) < 0.001)
    }

    @MainActor
    @Test func multiPagePDFVisiblySeparatesPagesWhileSinglePageStaysEdgeToEdge() async throws {
        let multiURL = try makeDocument()
        defer { try? FileManager.default.removeItem(at: multiURL) }
        let multi = try await loadPDFPresentation(multiURL, pageIndex: 0)
        defer { multi.invalidate() }
        PDFPresentationTestWindow.shared.host.mount(.pdf(multi))
        try await multi.prepare()

        let view = multi.canvasView.pdfView
        #expect(view.displaysPageBreaks)
        #expect(view.pageShadowsEnabled)
        #expect(view.pageBreakMargins.top > 0 && view.pageBreakMargins.bottom > 0)
        let firstPage = try #require(multi.document.page(at: 0))
        let secondPage = try #require(multi.document.page(at: 1))
        let firstRect = view.convert(firstPage.bounds(for: .cropBox), from: firstPage)
        let secondRect = view.convert(secondPage.bounds(for: .cropBox), from: secondPage)
        #expect(firstRect.minY - secondRect.maxY >= 8)

        let lightBackdrop = try resolvedBackdropColor(of: view, appearance: .aqua)
        #expect(lightBackdrop.alphaComponent > 0.99)
        #expect(lightBackdrop.redComponent < 0.92 && lightBackdrop.greenComponent < 0.92)
        let darkBackdrop = try resolvedBackdropColor(of: view, appearance: .darkAqua)
        #expect(darkBackdrop.alphaComponent > 0.99)
        #expect(darkBackdrop.redComponent < 0.3 && darkBackdrop.redComponent > 0.08)

        let singleURL = try makeSinglePageDocument()
        defer { try? FileManager.default.removeItem(at: singleURL) }
        let single = try await loadPDFPresentation(singleURL, pageIndex: 0)
        defer { single.invalidate() }
        PDFPresentationTestWindow.shared.host.mount(.pdf(single))
        try await single.prepare()
        let singleView = single.canvasView.pdfView
        #expect(!singleView.displaysPageBreaks)
        #expect(singleView.pageBreakMargins.top == 0 && singleView.pageBreakMargins.bottom == 0)
    }

    @MainActor
    @Test func discreteMouseWheelGlidesPDFSmoothlyAndStopsAtRest() async throws {
        let url = try makeDocument()
        defer { try? FileManager.default.removeItem(at: url) }
        let presentation = try await loadPDFPresentation(url, pageIndex: 0)
        defer { presentation.invalidate() }
        PDFPresentationTestWindow.shared.host.mount(.pdf(presentation))
        try await presentation.prepare()
        presentation.activate()
        presentation.setScale(2)

        let view = presentation.canvasView.pdfView
        let scroll = try #require(view.nativeScrollView)
        let startOrigin = scroll.contentView.bounds.origin
        let discreteWheel = try nativeDiscreteVerticalPDFWheel(lines: -3)
        #expect(view.consumeSmoothWheel(discreteWheel, atWindowPoint: CGPoint(x: 300, y: 200)))
        #expect(scroll.contentView.bounds.origin != startOrigin)

        let afterFirstSlice = scroll.contentView.bounds.origin
        try await waitForPDFPreparation {
            scroll.contentView.bounds.origin != afterFirstSlice
        }
        view.stopSmoothScroll()
    }

    @MainActor
    private func resolvedBackdropColor(of view: PDFView, appearance name: NSAppearance.Name) throws -> NSColor {
        let appearance = try #require(NSAppearance(named: name))
        let color = view.backgroundColor
        var resolved: NSColor?
        appearance.performAsCurrentDrawingAppearance {
            resolved = color.usingColorSpace(.sRGB)
        }
        return try #require(resolved)
    }

    private func makeSinglePageDocument() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-single-page-\(UUID().uuidString).pdf")
        let consumer = try #require(CGDataConsumer(url: url as CFURL))
        var mediaBox = CGRect(x: 0, y: 0, width: 400, height: 240)
        let context = try #require(CGContext(consumer: consumer, mediaBox: &mediaBox, nil))
        context.beginPDFPage(nil)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(mediaBox)
        context.endPDFPage()
        context.closePDF()
        return url
    }

    @MainActor
    func renderedMark(_ view: PDFView, page: PDFPage) async throws -> PDFRenderedSurfaceProbe.Mark {
        var result: PDFRenderedSurfaceProbe.Mark?
        try await waitForPDFPreparation {
            guard let image = PDFRenderedSurfaceProbe.snapshot(view, page: page) else { return false }
            result = PDFRenderedSurfaceProbe.landmark(.magenta, in: image)
            return result != nil
        }
        return try #require(result)
    }
}

@MainActor
private final class PDFViewportLayoutReceipt {
    var boundsChanges = 0
}

@MainActor
private func expectFullNativePDFViewport(_ view: OneViewPDFView) throws {
    let scroll = try #require(view.nativeScrollView)
    #expect(scroll.scrollerStyle == .overlay)
    #expect(!scroll.hasHorizontalScroller)
    #expect(!scroll.hasVerticalScroller)
    #expect(!scroll.automaticallyAdjustsContentInsets)
    let insets = scroll.contentInsets
    #expect(insets.top == 0 && insets.left == 0 && insets.bottom == 0 && insets.right == 0)
    #expect(scroll.documentView === view.documentView)
    #expect(view.convert(scroll.contentView.frame, from: scroll) == view.bounds)
    #expect(!scroll.subviews.contains { $0 is NSScroller && !$0.isHiddenOrHasHiddenAncestor })
}

private func nativeVerticalPDFScroll(delta: Int32, phase: CGScrollPhase) throws -> NSEvent {
    let event = try #require(CGEvent(
        scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: delta, wheel2: 0, wheel3: 0
    ))
    event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.rawValue))
    event.flags = []
    return try #require(NSEvent(cgEvent: event))
}

private func nativeDiscreteVerticalPDFWheel(lines: Int32) throws -> NSEvent {
    let event = try #require(CGEvent(
        scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: lines, wheel2: 0, wheel3: 0
    ))
    event.flags = []
    return try #require(NSEvent(cgEvent: event))
}
