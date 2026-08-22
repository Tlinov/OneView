import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct ImageIORasterDecoder: RasterDecoder {
    private struct PreparedSource {
        let source: CGImageSource
        let count: Int
        let description: SourceDescription
        let formatName: String
        let temporalModel: RasterTemporalModel
    }

    private struct SourceDescription {
        let geometry: ImageSourceGeometry
        let frameProperties: [CFString: Any]?
        let targetMaxPixelSize: Int
    }

    private struct AnimationTimingKeys {
        let dictionary: CFString
        let unclampedDelay: CFString
        let clampedDelay: CFString
    }

    func decode(_ url: URL, frameIndex: Int, maxPixelSize: Int) async throws -> RasterDecode {
        try autoreleasepool {
            try decodeSynchronously(
                url,
                frameIndex: frameIndex,
                maxPixelSize: maxPixelSize
            )
        }
    }

    private func decodeSynchronously(
        _ url: URL,
        frameIndex: Int,
        maxPixelSize: Int
    ) throws -> RasterDecode {
        let prepared = try PresentationInstrumentation.measure("PrepareSource") {
            try Self.prepareSource(
                url,
                frameIndex: frameIndex,
                maxPixelSize: maxPixelSize
            )
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: prepared.description.targetMaxPixelSize,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceDecodeToHDR: true,
        ]

        let image = try PresentationInstrumentation.measure("FirstExactFrame") {
            guard let image = CGImageSourceCreateThumbnailAtIndex(
                prepared.source,
                frameIndex,
                options as CFDictionary
            ) else {
                throw PresentationPreparationError.renderingFailed
            }
            return image
        }

        let sourceGeometry = prepared.description.geometry.size == .zero
            ? ImageSourceGeometry.pixels(CGSize(width: image.width, height: image.height))
            : prepared.description.geometry
        let duration: TimeInterval? = if case .animation = prepared.temporalModel {
            Self.frameDuration(prepared.description.frameProperties) ?? 0.1
        } else {
            nil
        }
        return RasterDecode(
            container: RasterContainer(
                sourceGeometry: sourceGeometry,
                formatName: prepared.formatName,
                frameCount: prepared.count,
                temporalModel: prepared.temporalModel,
                colorMetadata: RasterColorMetadata(
                    colorSpaceName: image.colorSpace?.name as String?,
                    bitsPerComponent: image.bitsPerComponent,
                    usesExtendedRange: image.bitsPerComponent > 8
                )
            ),
            frame: RasterFrame(
                image: image,
                index: frameIndex,
                duration: duration
            )
        )
    }

    private static func prepareSource(
        _ url: URL,
        frameIndex: Int,
        maxPixelSize: Int
    ) throws -> PreparedSource {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [
            kCGImageSourceShouldCache: false,
        ] as CFDictionary) else {
            throw PresentationPreparationError.unreadable
        }
        let count = CGImageSourceGetCount(source)
        guard count > 0, frameIndex >= 0, frameIndex < count else {
            throw PresentationPreparationError.unsupported
        }
        let description = describe(
            source,
            frameIndex: frameIndex,
            maxPixelSize: maxPixelSize
        )
        let typeIdentifier = CGImageSourceGetType(source) as String?
        let formatName = typeIdentifier
            .flatMap(UTType.init)
            .flatMap(\.preferredFilenameExtension)?
            .uppercased() ?? url.pathExtension.uppercased()
        return PreparedSource(
            source: source,
            count: count,
            description: description,
            formatName: formatName,
            temporalModel: temporalModel(source: source, frameCount: count)
        )
    }

    private static func describe(
        _ source: CGImageSource,
        frameIndex: Int,
        maxPixelSize: Int
    ) -> SourceDescription {
        let containerProperties = CGImageSourceCopyProperties(source, nil) as? [CFString: Any]
        let frameProperties = CGImageSourceCopyPropertiesAtIndex(source, frameIndex, nil)
            as? [CFString: Any]
        let width = number(
            frameProperties?[kCGImagePropertyPixelWidth] ?? containerProperties?[kCGImagePropertyPixelWidth]
        )
        let height = number(
            frameProperties?[kCGImagePropertyPixelHeight] ?? containerProperties?[kCGImagePropertyPixelHeight]
        )
        let orientation = Int(number(frameProperties?[kCGImagePropertyOrientation]))
        let size = [5, 6, 7, 8].contains(orientation)
            ? CGSize(width: height, height: width)
            : CGSize(width: width, height: height)
        let sourceMaxPixelSize = Int(max(width, height))
        return SourceDescription(
            geometry: .pixels(size),
            frameProperties: frameProperties,
            targetMaxPixelSize: sourceMaxPixelSize > 0
                ? min(maxPixelSize, sourceMaxPixelSize)
                : maxPixelSize
        )
    }

    private static func number(_ value: Any?) -> CGFloat {
        (value as? NSNumber).map { CGFloat(truncating: $0) } ?? 0
    }

    private static func temporalModel(
        source: CGImageSource,
        frameCount: Int
    ) -> RasterTemporalModel {
        guard frameCount > 1 else { return .still }
        let probes = 0 ..< min(frameCount, 3)
        let hasAuthoredTiming = probes.contains { index in
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil)
                as? [CFString: Any]
            return frameDuration(properties) != nil
        }
        return hasAuthoredTiming
            ? .animation(RasterFrameTimeline(count: frameCount))
            : .pages(count: frameCount)
    }

    private static func frameDuration(_ properties: [CFString: Any]?) -> TimeInterval? {
        let timingKeys = [
            AnimationTimingKeys(
                dictionary: kCGImagePropertyGIFDictionary,
                unclampedDelay: kCGImagePropertyGIFUnclampedDelayTime,
                clampedDelay: kCGImagePropertyGIFDelayTime
            ),
            AnimationTimingKeys(
                dictionary: kCGImagePropertyPNGDictionary,
                unclampedDelay: kCGImagePropertyAPNGUnclampedDelayTime,
                clampedDelay: kCGImagePropertyAPNGDelayTime
            ),
            AnimationTimingKeys(
                dictionary: kCGImagePropertyWebPDictionary,
                unclampedDelay: kCGImagePropertyWebPUnclampedDelayTime,
                clampedDelay: kCGImagePropertyWebPDelayTime
            ),
            AnimationTimingKeys(
                dictionary: kCGImagePropertyHEICSDictionary,
                unclampedDelay: kCGImagePropertyHEICSUnclampedDelayTime,
                clampedDelay: kCGImagePropertyHEICSDelayTime
            ),
            AnimationTimingKeys(
                dictionary: kCGImagePropertyAVISDictionary,
                unclampedDelay: kCGImagePropertyHEICSUnclampedDelayTime,
                clampedDelay: kCGImagePropertyHEICSDelayTime
            ),
        ]
        for keys in timingKeys {
            guard let dictionary = properties?[keys.dictionary] as? [CFString: Any],
                  let value = dictionary[keys.unclampedDelay] ?? dictionary[keys.clampedDelay]
            else { continue }
            return max(TimeInterval(number(value)), 0.02)
        }
        return nil
    }
}
