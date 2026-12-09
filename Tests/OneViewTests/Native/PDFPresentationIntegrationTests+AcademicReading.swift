import AppKit
import CoreText
import Foundation
@testable import OneView
@testable import OneViewApplication
import PDFKit
import Testing

extension PDFPresentationIntegrationTests {
    @MainActor
    @Test func fitTextColumnCropsWideMarginsAndRefitsAcrossViewportResize() async throws {
        let url = try makeAcademicManuscriptDocument()
        defer { try? FileManager.default.removeItem(at: url) }

        let presentation = try await loadPDFPresentation(url, pageIndex: 0)
        defer { presentation.invalidate() }
        let host = PDFPresentationTestWindow.shared.host
        host.mount(.pdf(presentation))
        try await presentation.prepare()
        presentation.activate()

        let view = presentation.canvasView.pdfView
        presentation.fitWidth()
        let fullPageScale = view.scaleFactor

        presentation.fitTextColumn()
        let textColumnScale = view.scaleFactor
        // A4 width is 595 pt while the body column spans ~355 pt (+36 pt breathing = ~391 pt).
        #expect(textColumnScale > fullPageScale * 1.32)
        #expect(presentation.fitIntent == .textColumn)

        let previousWidth = presentation.canvasView.frame.width
        presentation.canvasView.setFrameSize(CGSize(width: 480, height: 400))
        defer { presentation.canvasView.setFrameSize(CGSize(width: previousWidth, height: 400)) }
        let expectedResizedScale = textColumnScale * (480 / previousWidth)
        #expect(abs(view.scaleFactor - expectedResizedScale) < 0.02)
    }

    @MainActor
    @Test func internalLinkPreviewRendersTargetSnippetAndExactHistoryRestoresSubpixelLine() async throws {
        let url = try makeAcademicManuscriptDocument()
        defer { try? FileManager.default.removeItem(at: url) }

        let presentation = try await loadPDFPresentation(url, pageIndex: 0)
        defer { presentation.invalidate() }
        PDFPresentationTestWindow.shared.host.mount(.pdf(presentation))
        try await presentation.prepare()
        presentation.activate()

        let view = presentation.canvasView.pdfView
        let firstPage = try #require(presentation.document.page(at: 0))
        presentation.setScale(1.8)
        let readingAnchorOnFirstPage = CGPoint(x: 180, y: 660)
        let centerInView = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        presentation.positionDocument(point: readingAnchorOnFirstPage, on: firstPage, at: centerInView)

        let linkCenterOnPage = CGPoint(x: 200, y: 744)
        let linkPointInView = view.convert(linkCenterOnPage, from: firstPage)

        #expect(presentation.evaluateLinkPreview(at: linkPointInView, pinned: false))
        let preview = try #require(presentation.linkPreview.activePreview)
        #expect(preview.targetPageIndex == 1)
        #expect(preview.sectionTitle == "Section 2. Theorems")
        #expect(preview.snippetImage.width > 200)
        #expect(preview.snippetImage.height > 100)

        presentation.navigateToPreviewItem(preview)
        #expect(presentation.linkPreview.activePreview == nil)
        #expect(presentation.pageIndex == 1)
        #expect(presentation.canGoBack)

        presentation.goBack()
        #expect(presentation.pageIndex == 0)
        #expect(abs(view.scaleFactor - 1.8) < 0.001)
        let restoredInView = view.convert(readingAnchorOnFirstPage, from: firstPage)
        let backing = max(view.window?.backingScaleFactor ?? 1, 1)
        #expect(abs(restoredInView.x - centerInView.x) * backing <= 1.5)
        #expect(abs(restoredInView.y - centerInView.y) * backing <= 1.5)
        #expect(presentation.canGoForward)

        presentation.goForward()
        #expect(presentation.pageIndex == 1)
    }

    @Test func scientificTextExtractorHealsHyphenationAndLigaturesWhilePreservingCompoundsAndParagraphs() {
        let lines: [PDFScientificTextExtractor.LineSample] = [
            .init(
                text: "Понятие различи-",
                pageIndex: 0,
                bounds: CGRect(x: 120, y: 700, width: 350, height: 12)
            ),
            .init(
                text: "мости и \u{FB01}eld \u{FB02}ow по-",
                pageIndex: 0,
                bounds: CGRect(x: 120, y: 684, width: 348, height: 12)
            ),
            .init(
                text: "новому раскрывают время.",
                pageIndex: 0,
                bounds: CGRect(x: 120, y: 668, width: 210, height: 12)
            ),
            .init(
                text: "§ 2. Основное тождество L = R",
                pageIndex: 0,
                bounds: CGRect(x: 120, y: 636, width: 260, height: 14)
            ),
        ]

        let extracted = PDFScientificTextExtractor.assemble(lines: lines)
        #expect(
            extracted
                == "Понятие различимости и field flow по-новому раскрывают время.\n§ 2. Основное тождество L = R"
        )
    }

    private func makeAcademicManuscriptDocument() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-academic-\(UUID().uuidString).pdf")
        var pageOneStream = "0.12 0.14 0.14 rg\n"
        for lineIdx in 0 ..< 14 {
            let lineY = 700 - lineIdx * 28
            pageOneStream += "120 \(lineY) 355 8 re f\n"
        }
        pageOneStream += "BT /F1 16 Tf 120 740 Td (See Theorem 2.1 on page 2) Tj ET"

        var pageTwoStream = "0.12 0.14 0.14 rg\n"
        for lineIdx in 0 ..< 14 {
            let lineY = 700 - lineIdx * 28
            pageTwoStream += "120 \(lineY) 355 8 re f\n"
        }
        pageTwoStream += "BT /F1 16 Tf 120 740 Td (Theorem 2.1: L = R) Tj ET"

        // Uses real LaTeX hyperref `/Names -> /Dests` named GoTo destination (`theorem.2.1`)
        // to prove ISO-32000 named-destination resolution end-to-end.
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R /Outlines 7 0 R /Names << /Dests 11 0 R >> >>",
            "<< /Type /Pages /Count 2 /Kids [3 0 R 4 0 R] >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842]"
                + " /Resources << /Font << /F1 8 0 R >> >> /Contents 5 0 R /Annots [12 0 R] >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842]"
                + " /Resources << /Font << /F1 8 0 R >> >> /Contents 6 0 R >>",
            "<< /Length \(pageOneStream.utf8.count) >>\nstream\n\(pageOneStream)\nendstream",
            "<< /Length \(pageTwoStream.utf8.count) >>\nstream\n\(pageTwoStream)\nendstream",
            "<< /Type /Outlines /First 9 0 R /Last 10 0 R /Count 2 >>",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
            "<< /Title (Section 1. Introduction) /Parent 7 0 R /Next 10 0 R /Dest [3 0 R /XYZ 120 760 null] >>",
            "<< /Title (Section 2. Theorems) /Parent 7 0 R /Prev 9 0 R /Dest [4 0 R /XYZ 120 750 null] >>",
            "<< /Names [(theorem.2.1) << /D [4 0 R /XYZ 120 750 null] >>] >>",
            "<< /Type /Annot /Subtype /Link /Rect [120 732 340 758] /Border [0 0 0]"
                + " /A << /S /GoTo /D (theorem.2.1) >> >>",
        ]
        var output = "%PDF-1.4\n"
        var offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(output.utf8.count)
            output += "\(index + 1) 0 obj\n\(object)\nendobj\n"
        }
        let xref = output.utf8.count
        output += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for offset in offsets {
            output += String(format: "%010d 00000 n \n", offset)
        }
        output += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        try Data(output.utf8).write(to: url)
        return url
    }
}
