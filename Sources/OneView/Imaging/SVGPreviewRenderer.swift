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

            let image = try Self.rasterImage(
                vector,
                size: Self.rasterSize(sourceSize: sourceSize, maxPixelSize: max(request.maxPixelSize, 1))
            )

            return PassivePreviewArtifact(
                image: image,
                sourceGeometry: .points(sourceSize),
                formatName: "SVG",
                itemIndex: 0,
                itemCount: 1
            )
        }
    }

    /// The request is in physical pixels. An implicit AppKit graphics context
    /// would multiply the proposed point rectangle by the current display scale.
    private static func rasterImage(_ vector: NSImage, size: CGSize) throws -> CGImage {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil,
                  width: Int(size.width),
                  height: Int(size.height),
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { throw PresentationPreparationError.renderingFailed }
        let rectangle = CGRect(origin: .zero, size: size)
        context.clear(rectangle)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        vector.draw(
            in: rectangle,
            from: .zero,
            operation: .copy,
            fraction: 1,
            respectFlipped: false,
            hints: nil
        )
        guard let image = context.makeImage() else { throw PresentationPreparationError.renderingFailed }
        return image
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
