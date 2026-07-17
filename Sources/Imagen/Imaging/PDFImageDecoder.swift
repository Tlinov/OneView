import AppKit
import CoreGraphics
import Foundation
import PDFKit

struct PDFImageDecoder: ImageDecoder {
    let name = "PDFKit"

    func canDecode(_ url: URL) -> Bool {
        url.pathExtension.caseInsensitiveCompare("pdf") == .orderedSame
    }

    func decode(_ url: URL, maxPixelSize: Int) async throws -> DecodedImage {
        guard let document = PDFDocument(url: url), let page = document.page(at: 0) else {
            throw ImageDecodingError.unreadable
        }

        let bounds = page.bounds(for: .mediaBox)
        let target = RenderPolicy.constrainedSize(
            source: bounds.size,
            maxPixelSize: maxPixelSize
        )
        let scale = min(
            CGFloat(maxPixelSize) / max(bounds.width, 1),
            CGFloat(maxPixelSize) / max(bounds.height, 1)
        )
        let renderedSize = scale > 1
            ? CGSize(width: bounds.width * scale, height: bounds.height * scale)
            : target
        let thumbnail = page.thumbnail(of: renderedSize, for: .mediaBox)

        guard let image = thumbnail.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            throw ImageDecodingError.renderingFailed
        }

        return DecodedImage(
            image: image,
            sourcePixelSize: bounds.size,
            formatName: "PDF",
            frameCount: document.pageCount,
            colorProfile: nil,
            decoderName: name
        )
    }
}
