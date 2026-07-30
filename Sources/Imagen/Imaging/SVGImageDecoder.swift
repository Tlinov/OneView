import AppKit
import Foundation

/// Rasterizes SVG through AppKit's native vector representation. Quick Look is
/// intentionally not involved: its thumbnail service may fail or return an
/// empty preview for otherwise valid SVG documents.
struct SVGImageDecoder: ImageDecoder {
    func decode(_ url: URL, frameIndex: Int, maxPixelSize: Int) async throws -> DecodedImage {
        guard url.pathExtension.lowercased() == "svg" else {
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
