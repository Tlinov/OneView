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
        try await decode(ImageDecodeRequest(
            url: url,
            frameIndex: frameIndex,
            maxPixelSize: maxPixelSize,
            priority: Task.currentPriority
        ))
    }

    func decode(_ request: ImageDecodeRequest) async throws -> DecodedImage {
        guard request.url.pathExtension.caseInsensitiveCompare("pdf") == .orderedSame else {
            throw ImageDecodingError.unsupported
        }

        return try await store.render(request.url, priority: request.priority) { document in
            guard !document.isLocked else {
                throw ImageDecodingError.passwordProtected
            }
            guard request.frameIndex >= 0, let page = document.page(at: request.frameIndex) else {
                throw ImageDecodingError.unreadable
            }

            let bounds = page.bounds(for: .mediaBox)
            let sourceSize = displayedSize(of: bounds.size, rotation: page.rotation)
            let target = ImageRenderPolicy.constrainedSize(
                source: sourceSize,
                maxPixelSize: request.maxPixelSize
            )
            let scale = min(
                CGFloat(request.maxPixelSize) / max(sourceSize.width, 1),
                CGFloat(request.maxPixelSize) / max(sourceSize.height, 1)
            )
            let renderedSize = scale > 1
                ? CGSize(width: sourceSize.width * scale, height: sourceSize.height * scale)
                : target
            try Task.checkCancellation()
            let thumbnail = page.thumbnail(of: renderedSize, for: .mediaBox)

            guard let image = thumbnail.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                throw ImageDecodingError.renderingFailed
            }

            return DecodedImage(
                image: image,
                sourceGeometry: .points(sourceSize),
                formatName: "PDF",
                frameIndex: request.frameIndex,
                frameCount: document.pageCount,
                frameDuration: nil
            )
        }
    }

    private func displayedSize(of mediaBoxSize: CGSize, rotation: Int) -> CGSize {
        let normalizedRotation = ((rotation % 360) + 360) % 360
        guard normalizedRotation == 90 || normalizedRotation == 270 else {
            return mediaBoxSize
        }
        return CGSize(width: mediaBoxSize.height, height: mediaBoxSize.width)
    }
}
