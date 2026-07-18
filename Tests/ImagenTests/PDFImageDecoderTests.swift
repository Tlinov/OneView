import CoreGraphics
import Foundation
@testable import Imagen
import PDFKit
import Testing

struct PDFImageDecoderTests {
    @Test func decodesRequestedPage() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("imagen-pages-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: url) }

        let consumer = try #require(CGDataConsumer(url: url as CFURL))
        var mediaBox = CGRect(x: 0, y: 0, width: 400, height: 300)
        let context = try #require(CGContext(consumer: consumer, mediaBox: &mediaBox, nil))
        for color in [CGColor(gray: 0.2, alpha: 1), CGColor(gray: 0.8, alpha: 1)] {
            context.beginPDFPage(nil)
            context.setFillColor(color)
            context.fill(mediaBox)
            context.endPDFPage()
        }
        context.closePDF()

        let decoded = try await PDFImageDecoder().decode(url, frameIndex: 1, maxPixelSize: 800)

        #expect(decoded.frameIndex == 1)
        #expect(decoded.frameCount == 2)
        #expect(!decoded.isAnimated)
        #expect(decoded.isPaginated)
        #expect(decoded.image.width > 0)
    }

    @Test func rejectsNonPDFExtensionBeforeOpeningDocument() async {
        let url = URL(fileURLWithPath: "/tmp/imagen-not-a-pdf.png")

        await #expect(throws: ImageDecodingError.unsupported) {
            _ = try await PDFImageDecoder().decode(url, frameIndex: 0, maxPixelSize: 800)
        }
    }

    @Test func parsesTheDocumentOnceAcrossPagesAndZoomLevels() async throws {
        let url = try makePDF(pages: 2)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = PDFDocumentStore()
        let decoder = PDFImageDecoder(store: store)

        _ = try await decoder.decode(url, frameIndex: 0, maxPixelSize: 800)
        _ = try await decoder.decode(url, frameIndex: 1, maxPixelSize: 800)
        _ = try await decoder.decode(url, frameIndex: 0, maxPixelSize: 4096)

        #expect(store.documentLoads == 1)
    }

    @Test func contentChangeInvalidatesTheParsedDocument() async throws {
        let url = try makePDF(pages: 2)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = PDFDocumentStore()
        let decoder = PDFImageDecoder(store: store)

        let before = try await decoder.decode(url, frameIndex: 0, maxPixelSize: 400)
        #expect(before.frameCount == 2)

        try FileManager.default.removeItem(at: url)
        let replacement = try makePDF(pages: 1)
        try FileManager.default.moveItem(at: replacement, to: url)

        let after = try await decoder.decode(url, frameIndex: 0, maxPixelSize: 400)
        #expect(after.frameCount == 1)
        #expect(store.documentLoads == 2)
    }

    @Test func reportsPasswordProtectedPDFHonestly() async throws {
        let plain = try makePDF(pages: 1)
        defer { try? FileManager.default.removeItem(at: plain) }
        let locked = FileManager.default.temporaryDirectory
            .appendingPathComponent("imagen-locked-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: locked) }

        let document = try #require(PDFDocument(url: plain))
        #expect(document.write(to: locked, withOptions: [
            .userPasswordOption: "secret",
            .ownerPasswordOption: "secret",
        ]))

        await #expect(throws: ImageDecodingError.passwordProtected) {
            _ = try await PDFImageDecoder().decode(locked, frameIndex: 0, maxPixelSize: 400)
        }
    }

    private func makePDF(pages: Int) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("imagen-pdf-\(UUID().uuidString).pdf")
        let consumer = try #require(CGDataConsumer(url: url as CFURL))
        var mediaBox = CGRect(x: 0, y: 0, width: 400, height: 300)
        let context = try #require(CGContext(consumer: consumer, mediaBox: &mediaBox, nil))
        for page in 0 ..< pages {
            context.beginPDFPage(nil)
            context.setFillColor(CGColor(gray: 0.2 + 0.5 * CGFloat(page % 2), alpha: 1))
            context.fill(mediaBox)
            context.endPDFPage()
        }
        context.closePDF()
        return url
    }
}
