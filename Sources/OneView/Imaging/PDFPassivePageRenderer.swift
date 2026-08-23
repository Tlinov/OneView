import AppKit
import Foundation
@preconcurrency import PDFKit

enum PDFPassivePageRenderer {
    static func render(
        _ document: PDFDocument,
        request: PassivePreviewRequest
    ) throws -> PassivePreviewArtifact {
        guard !document.isLocked else {
            throw PresentationPreparationError.passwordProtected
        }
        guard request.itemIndex >= 0, let page = document.page(at: request.itemIndex) else {
            throw PresentationPreparationError.unreadable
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
        let thumbnail = page.thumbnail(of: renderedSize, for: .mediaBox)
        guard let image = thumbnail.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            throw PresentationPreparationError.renderingFailed
        }

        return PassivePreviewArtifact(
            image: image,
            sourceGeometry: .points(sourceSize),
            formatName: "PDF",
            itemIndex: request.itemIndex,
            itemCount: document.pageCount
        )
    }

    private static func displayedSize(of mediaBoxSize: CGSize, rotation: Int) -> CGSize {
        let normalizedRotation = ((rotation % 360) + 360) % 360
        guard normalizedRotation == 90 || normalizedRotation == 270 else {
            return mediaBoxSize
        }
        return CGSize(width: mediaBoxSize.height, height: mediaBoxSize.width)
    }
}

// One dedicated executor domain for passive PDFKit work. A document is
// created, queried, rendered, and cleared only on this serial queue. The
// wrapper may travel between async coordinators, but the PDFKit object itself
