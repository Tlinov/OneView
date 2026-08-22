import AppKit
import Foundation

/// Produces a bounded still image only for passive previews and thumbnails.
/// The main viewer preserves SVG as a live WebKit presentation instead.
struct SVGPreviewRenderer: ImageDecoder {
    func decode(_ url: URL, frameIndex: Int, maxPixelSize: Int) async throws -> DecodedImage {
        guard (try? SVGSourceSniffer.recognizes(url)) == true else {
            throw ImageDecodingError.unsupported
        }
        guard frameIndex == 0 else {
            throw ImageDecodingError.unsupported
        }
        try Task.checkCancellation()

        return try autoreleasepool {
            guard let vector = NSImage(contentsOf: url) else {
                throw ImageDecodingError.unreadable
            }
            let sourceSize = vector.size
            guard sourceSize.width.isFinite, sourceSize.height.isFinite,
                  sourceSize.width > 0, sourceSize.height > 0
            else {
                throw ImageDecodingError.renderingFailed
            }

            var rasterRect = CGRect(
                origin: .zero,
                size: Self.rasterSize(
                    sourceSize: sourceSize,
                    maxPixelSize: max(maxPixelSize, 1)
                )
            )
            guard let image = vector.cgImage(
                forProposedRect: &rasterRect,
                context: nil,
                hints: nil
            ) else {
                throw ImageDecodingError.renderingFailed
            }

            return DecodedImage(
                image: image,
                sourceGeometry: .points(sourceSize),
                formatName: "SVG",
                frameIndex: 0,
                frameCount: 1,
                frameDuration: nil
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
