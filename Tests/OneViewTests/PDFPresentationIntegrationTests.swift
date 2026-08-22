import AppKit
import CoreText
import Foundation
@testable import OneView
import PDFKit
import Testing

struct PDFPresentationIntegrationTests {
    @MainActor
    @Test func livePDFKeepsTextLinksAndVectorZoomInOneController() async throws {
        let url = try makeDocument()
        defer { try? FileManager.default.removeItem(at: url) }

        let presentation = try await PDFPresentationController.load(url, pageIndex: 0)
        defer { presentation.invalidate() }
        let host = PresentationPreparationHostView(frame: CGRect(x: 0, y: 0, width: 600, height: 400))
        host.mount(.pdf(presentation))
        try await presentation.prepare()

        #expect(presentation.pageCount == 2)
        #expect(presentation.canvasView.pdfView.document === presentation.document)
        #expect(presentation.canvasView.pdfView.displayMode == .singlePage)
        let selection = try #require(
            presentation.document.findString("OneView", withOptions: .caseInsensitive).first
        )
        #expect(selection.string?.contains("OneView") == true)
        presentation.canvasView.pdfView.setCurrentSelection(selection, animate: false)
        #expect(presentation.canvasView.pdfView.currentSelection?.string?.contains("OneView") == true)

        let page = try #require(presentation.document.page(at: 0))
        #expect(page.annotations.contains(where: { $0.url?.absoluteString == "https://oneview.local" }))

        presentation.canvasView.imageCanvasSetMagnification(16, centeredAt: .zero)
        #expect(abs(presentation.canvasView.pdfView.scaleFactor - 16) < 0.001)
    }

    @MainActor
    @Test func mixedPageGeometryChangesInsideTheSameNativePresentation() async throws {
        let url = try makeDocument()
        defer { try? FileManager.default.removeItem(at: url) }

        let presentation = try await PDFPresentationController.load(url, pageIndex: 0)
        defer { presentation.invalidate() }
        let identity = ObjectIdentifier(presentation)
        let firstGeometry = presentation.sourceGeometry

        #expect(presentation.selectPage(at: 1))
        #expect(ObjectIdentifier(presentation) == identity)
        #expect(presentation.pageIndex == 1)
        #expect(presentation.sourceGeometry != firstGeometry)
        #expect(presentation.canvasView.pdfView.currentPage === presentation.document.page(at: 1))
    }

    @MainActor
    @Test func zoomedPDFHandsAnEdgeDragFromPDFKitToFileNavigation() async throws {
        let url = try makeDocument()
        defer { try? FileManager.default.removeItem(at: url) }
        let presentation = try await PDFPresentationController.load(url, pageIndex: 0)
        defer { presentation.invalidate() }
        let viewport = CGSize(width: 400, height: 240)
        let scrollView = ImageCanvasScrollView(frame: CGRect(origin: .zero, size: viewport))
        scrollView.contentScalingMode = .documentResize
        scrollView.documentView = presentation.canvasView
        scrollView.updateImagePointSize(presentation.sourceGeometry.size)
        scrollView.layoutSubtreeIfNeeded()
        scrollView.fitImage()
        scrollView.changeMagnification(by: 2)
        #expect(presentation.canvasView.pdfView.frame == presentation.canvasView.bounds)
        scrollView.contentView.scroll(to: CGPoint(x: 200, y: 0))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        var directions: [NavigationDirection] = []
        scrollView.navigateHorizontally = { directions.append($0) }

        try presentation.canvasView.pdfView.scrollWheel(with: #require(horizontalScrollEvent(
            delta: 20,
            phase: .began
        )))
        #expect(directions.isEmpty)
        scrollView.contentView.scroll(to: CGPoint(x: 0, y: 0))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        let edgeOrigin = scrollView.contentView.bounds.origin
        try presentation.canvasView.pdfView.scrollWheel(with: #require(horizontalScrollEvent(
            delta: 47,
            phase: .changed
        )))
        #expect(directions.isEmpty)
        #expect(scrollView.contentView.bounds.origin == edgeOrigin)
        try presentation.canvasView.pdfView.scrollWheel(with: #require(horizontalScrollEvent(
            delta: 1,
            phase: .changed
        )))

        #expect(directions == [.next])
        #expect(scrollView.contentView.bounds.origin == edgeOrigin)
    }

    @MainActor
    @Test func lockedPDFFailsBeforePublishingANativeSurface() async throws {
        let plain = try makeDocument()
        defer { try? FileManager.default.removeItem(at: plain) }
        let locked = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-live-locked-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: locked) }
        let document = try #require(PDFDocument(url: plain))
        #expect(document.write(to: locked, withOptions: [
            .userPasswordOption: "secret",
            .ownerPasswordOption: "secret",
        ]))

        await #expect(throws: PresentationPreparationError.passwordProtected) {
            _ = try await PDFPresentationController.load(locked, pageIndex: 0)
        }
    }

    @MainActor
    @Test func mainPDFPresentationNeverEntersTheRasterPipeline() async throws {
        let url = try makeDocument()
        defer { try? FileManager.default.removeItem(at: url) }
        let probe = PDFRasterProbe()
        let viewer = ViewerModel(
            pipeline: RasterPipeline(decoder: PDFForbiddenRasterDecoder(probe: probe))
        )

        viewer.open(url)
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(2))
        while !viewer.hasLivePDF, clock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }

        #expect(viewer.hasLivePDF)
        #expect(await probe.calls == 0)
    }

    private func makeDocument() throws -> URL {
        let baseURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-live-pdf-source-\(UUID().uuidString).pdf")
        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-live-pdf-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: baseURL) }
        let consumer = try #require(CGDataConsumer(url: baseURL as CFURL))
        var mediaBox = CGRect(x: 0, y: 0, width: 400, height: 240)
        let context = try #require(CGContext(consumer: consumer, mediaBox: &mediaBox, nil))

        context.beginPDFPage(nil)
        draw("Selectable OneView", in: context, at: CGPoint(x: 40, y: 140))
        context.endPDFPage()

        mediaBox = CGRect(x: 0, y: 0, width: 300, height: 500)
        let mediaBoxData = withUnsafeBytes(of: &mediaBox) { Data($0) }
        context.beginPDFPage([kCGPDFContextMediaBox: mediaBoxData] as CFDictionary)
        draw("Second page", in: context, at: CGPoint(x: 40, y: 400))
        context.endPDFPage()
        context.closePDF()

        let document = try #require(PDFDocument(url: baseURL))
        let firstPage = try #require(document.page(at: 0))
        let link = PDFAnnotation(
            bounds: CGRect(x: 35, y: 125, width: 220, height: 40),
            forType: .link,
            withProperties: nil
        )
        link.url = URL(string: "https://oneview.local")
        firstPage.addAnnotation(link)
        #expect(document.write(to: outputURL))
        return outputURL
    }

    private func draw(_ string: String, in context: CGContext, at point: CGPoint) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 28, weight: .medium),
            .foregroundColor: NSColor.black,
        ]
        let line = CTLineCreateWithAttributedString(
            NSAttributedString(string: string, attributes: attributes)
        )
        context.textPosition = point
        CTLineDraw(line, context)
    }

    private func horizontalScrollEvent(
        delta: Int32,
        phase: CGScrollPhase
    ) -> NSEvent? {
        guard let event = CGEvent(
            scrollWheelEvent2Source: nil,
            units: .pixel,
            wheelCount: 2,
            wheel1: 0,
            wheel2: delta,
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
    var hasLivePDF: Bool {
        guard case .presented(_, .pdf) = state else { return false }
        return true
    }
}

private actor PDFRasterProbe {
    private(set) var calls = 0

    func record() {
        calls += 1
    }
}

private struct PDFForbiddenRasterDecoder: RasterDecoder {
    let probe: PDFRasterProbe

    func decode(_: URL, frameIndex _: Int, maxPixelSize _: Int) async throws -> RasterDecode {
        await probe.record()
        throw PresentationPreparationError.unsupported
    }
}
