import AppKit
import CoreGraphics
import Foundation
import PDFKit

struct PDFImageDecoder: ImageDecoder {
    private let store: PDFDocumentStore

    init(store: PDFDocumentStore = PDFDocumentStore()) {
        self.store = store
    }

    func decode(_ url: URL, frameIndex: Int, maxPixelSize: Int) async throws -> DecodedImage {
        guard url.pathExtension.caseInsensitiveCompare("pdf") == .orderedSame else {
            throw ImageDecodingError.unsupported
        }

        return try await store.render(url) { document in
            guard !document.isLocked else {
                throw ImageDecodingError.passwordProtected
            }
            guard frameIndex >= 0, let page = document.page(at: frameIndex) else {
                throw ImageDecodingError.unreadable
            }

            let bounds = page.bounds(for: .mediaBox)
            let target = ImageRenderPolicy.constrainedSize(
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
            try Task.checkCancellation()
            let thumbnail = page.thumbnail(of: renderedSize, for: .mediaBox)

            guard let image = thumbnail.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                throw ImageDecodingError.renderingFailed
            }

            return DecodedImage(
                image: image,
                sourceGeometry: .points(bounds.size),
                formatName: "PDF",
                frameIndex: frameIndex,
                frameCount: document.pageCount,
                frameDuration: nil
            )
        }
    }
}
