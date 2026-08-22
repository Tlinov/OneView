import AppKit
import Foundation

/// Produces a bounded still image only for passive previews and thumbnails.
/// The main viewer preserves SVG as a live WebKit presentation instead.
struct SVGPreviewRenderer: PassivePreviewRendering {
    func render(_ request: PassivePreviewRequest) async throws -> PassivePreviewArtifact {
        guard (try? SVGSourceSniffer.recognizes(request.url)) == true else {
            throw PresentationPreparationError.unsupported
        }
        guard request.itemIndex == 0 else {
            throw PresentationPreparationError.unsupported
        }
        try Task.checkCancellation()

        return try autoreleasepool {
            guard let vector = NSImage(contentsOf: request.url) else {
                throw PresentationPreparationError.unreadable
            }
            let sourceSize = vector.size
            guard sourceSize.width.isFinite, sourceSize.height.isFinite,
                  sourceSize.width > 0, sourceSize.height > 0
            else {
                throw PresentationPreparationError.renderingFailed
            }

            var rasterRect = CGRect(
                origin: .zero,
                size: Self.rasterSize(
                    sourceSize: sourceSize,
                    maxPixelSize: max(request.maxPixelSize, 1)
                )
            )
            guard let image = vector.cgImage(
                forProposedRect: &rasterRect,
                context: nil,
                hints: nil
            ) else {
                throw PresentationPreparationError.renderingFailed
            }

            return PassivePreviewArtifact(
                image: image,
                sourceGeometry: .points(sourceSize),
                formatName: "SVG",
                itemIndex: 0,
                itemCount: 1
            )
        }
    }

    private static func rasterSize(sourceSize: CGSize, maxPixelSize: Int) -> CGSize {
        let longestEdge = max(sourceSize.width, sourceSize.height)
        let scale = CGFloat(maxPixelSize) / longestEdge
        return CGSize(
            width: max((sourceSize.width * scale).rounded(), 1),
            height: max((sourceSize.height * scale).rounded(), 1)
        )
    }
}
