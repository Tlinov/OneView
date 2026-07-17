import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct ImageIOImageDecoder: ImageDecoder {
    func canDecode(_ url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return false }
        return CGImageSourceGetCount(source) > 0
    }

    func decode(_ url: URL, frameIndex: Int, maxPixelSize: Int) async throws -> DecodedImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [
            kCGImageSourceShouldCache: false,
        ] as CFDictionary) else {
            throw ImageDecodingError.unreadable
        }

        let count = CGImageSourceGetCount(source)
        guard count > 0, frameIndex >= 0, frameIndex < count else {
            throw ImageDecodingError.unsupported
        }

        let containerProperties = CGImageSourceCopyProperties(source, nil) as? [CFString: Any]
        let frameProperties = CGImageSourceCopyPropertiesAtIndex(source, frameIndex, nil) as? [CFString: Any]
        let width = Self.number(
            containerProperties?[kCGImagePropertyPixelWidth] ?? frameProperties?[kCGImagePropertyPixelWidth]
        )
        let height = Self.number(
            containerProperties?[kCGImagePropertyPixelHeight] ?? frameProperties?[kCGImagePropertyPixelHeight]
        )
        let orientation = Self.number(frameProperties?[kCGImagePropertyOrientation])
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

        guard let image = CGImageSourceCreateThumbnailAtIndex(source, frameIndex, options as CFDictionary) else {
            throw ImageDecodingError.renderingFailed
        }

        let typeIdentifier = CGImageSourceGetType(source) as String?
        let format = typeIdentifier
            .flatMap(UTType.init)
            .flatMap(\.preferredFilenameExtension)?
            .uppercased() ?? url.pathExtension.uppercased()
        let decodedSourceSize = sourceSize == .zero ? CGSize(width: image.width, height: image.height) : sourceSize
        return DecodedImage(
            image: image,
            sourceGeometry: .pixels(decodedSourceSize),
            formatName: format,
            frameIndex: frameIndex,
            frameCount: count,
            frameDuration: Self.frameDuration(frameProperties)
        )
    }

    private static func number(_ value: Any?) -> CGFloat {
        (value as? NSNumber).map { CGFloat(truncating: $0) } ?? 0
    }

    private static func frameDuration(_ properties: [CFString: Any]?) -> TimeInterval? {
        let animationProperties = [
            (kCGImagePropertyGIFDictionary, kCGImagePropertyGIFUnclampedDelayTime, kCGImagePropertyGIFDelayTime),
            (kCGImagePropertyPNGDictionary, kCGImagePropertyAPNGUnclampedDelayTime, kCGImagePropertyAPNGDelayTime),
            (kCGImagePropertyWebPDictionary, kCGImagePropertyWebPUnclampedDelayTime, kCGImagePropertyWebPDelayTime),
            (kCGImagePropertyHEICSDictionary, kCGImagePropertyHEICSUnclampedDelayTime, kCGImagePropertyHEICSDelayTime),
        ]
        for (dictionaryKey, unclampedKey, clampedKey) in animationProperties {
            guard let dictionary = properties?[dictionaryKey] as? [CFString: Any] else { continue }
            let duration = Self.number(dictionary[unclampedKey] ?? dictionary[clampedKey])
            return max(TimeInterval(duration), 0.02)
        }
        return nil
    }
}
