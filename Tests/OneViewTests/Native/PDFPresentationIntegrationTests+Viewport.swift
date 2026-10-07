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
        presentation.windowScaler = geometry.pdfWindowScaler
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
