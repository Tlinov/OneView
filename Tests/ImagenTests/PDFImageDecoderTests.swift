import CoreGraphics
import Foundation
@testable import Imagen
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
}
