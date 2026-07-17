import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct ImageIOImageDecoder: ImageDecoder {
    let name = "ImageIO"

    func canDecode(_ url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return false }
        return CGImageSourceGetCount(source) > 0
    }

    func decode(_ url: URL, maxPixelSize: Int) async throws -> DecodedImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [
            kCGImageSourceShouldCache: false,
        ] as CFDictionary) else {
            throw ImageDecodingError.unreadable
        }

        let count = CGImageSourceGetCount(source)
        guard count > 0 else { throw ImageDecodingError.unsupported }

        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = Self.number(properties?[kCGImagePropertyPixelWidth])
        let height = Self.number(properties?[kCGImagePropertyPixelHeight])
        let orientation = Self.number(properties?[kCGImagePropertyOrientation])
        let rotatesDimensions = [5, 6, 7, 8].contains(Int(orientation))
        let sourceSize = rotatesDimensions
            ? CGSize(width: height, height: width)
            : CGSize(width: width, height: height)
        let sourceMaxPixelSize = Int(max(width, height))
        let targetMaxPixelSize = sourceMaxPixelSize > 0
            ? min(maxPixelSize, sourceMaxPixelSize)
            : maxPixelSize

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: targetMaxPixelSize,
            kCGImageSourceShouldCacheImmediately: true,
        ]

        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw ImageDecodingError.renderingFailed
        }

        let typeIdentifier = CGImageSourceGetType(source) as String?
        let format = typeIdentifier
            .flatMap(UTType.init)
            .flatMap(\.preferredFilenameExtension)?
            .uppercased() ?? url.pathExtension.uppercased()
        let profile = properties?[kCGImagePropertyProfileName] as? String

        return DecodedImage(
            image: image,
            sourcePixelSize: sourceSize == .zero
                ? CGSize(width: image.width, height: image.height)
                : sourceSize,
            formatName: format,
            frameCount: count,
            colorProfile: profile,
            decoderName: name
        )
    }

    private static func number(_ value: Any?) -> CGFloat {
        (value as? NSNumber).map { CGFloat(truncating: $0) } ?? 0
    }
}
