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
        let decodesToHDR: Bool
    }

    private struct AnimationTimingKeys {
        let dictionary: CFString
        let unclampedDelay: CFString
        let clampedDelay: CFString
    }

    private struct SourceProbe {
        let pixelSize: CGSize
        let typeIdentifier: String?
        let bitsPerComponent: Int
        let hasExtendedRangeAuxiliaryData: Bool
    }

    private let memoryBudget: PresentationMemoryBudget
    private let workingSetPolicy: RasterWorkingSetPolicy

    init(
        memoryBudget: PresentationMemoryBudget = .shared,
        workingSetPolicy: RasterWorkingSetPolicy = .standard
    ) {
        self.memoryBudget = memoryBudget
        self.workingSetPolicy = workingSetPolicy
    }

    func decode(_ url: URL, frameIndex: Int, maxPixelSize: Int) async throws -> RasterDecode {
        try await decode(RasterDecodeRequest(
            url: url,
            frameIndex: frameIndex,
            maxPixelSize: maxPixelSize,
            priority: Task.currentPriority
        ))
    }

    func decode(_ request: RasterDecodeRequest) async throws -> RasterDecode {
        try Self.requireFingerprint(request.expectedFingerprint, at: request.url)
        let probe = try autoreleasepool {
            try Self.probeSource(request.url, frameIndex: request.frameIndex)
        }
        try Self.requireFingerprint(request.expectedFingerprint, at: request.url)
        let plan = workingSetPolicy.plan(
            sourcePixelSize: probe.pixelSize,
            requestedMaxPixelSize: request.maxPixelSize,
            typeIdentifier: probe.typeIdentifier,
            filenameExtension: request.url.pathExtension,
            sourceBitsPerComponent: probe.bitsPerComponent,
            hasExtendedRangeAuxiliaryData: probe.hasExtendedRangeAuxiliaryData
        )
        return try await memoryBudget.withReservation(
            cost: plan.reservedWorkingBytes,
            priority: .init(taskPriority: request.priority)
        ) {
            try Task.checkCancellation()
            try Self.requireFingerprint(request.expectedFingerprint, at: request.url)
            let decoded = try autoreleasepool {
                try Self.decodeSynchronously(
                    request.url,
                    frameIndex: request.frameIndex,
                    maxPixelSize: plan.effectiveMaxPixelSize,
                    expectedFingerprint: request.expectedFingerprint
                )
            }
            try Self.requireFingerprint(request.expectedFingerprint, at: request.url)
            try Task.checkCancellation()
            return RasterDecode(
                container: decoded.container,
                frame: decoded.frame,
                effectiveMaxPixelSize: max(decoded.frame.image.width, decoded.frame.image.height)
            )
        }
    }

    private static func decodeSynchronously(
        _ url: URL,
        frameIndex: Int,
        maxPixelSize: Int,
        expectedFingerprint: String
    ) throws -> RasterDecode {
        try requireFingerprint(expectedFingerprint, at: url)
        let prepared = try PresentationInstrumentation.measure("PrepareSource") {
            try Self.prepareSource(
                url,
                frameIndex: frameIndex,
                maxPixelSize: maxPixelSize
            )
        }
        try requireFingerprint(expectedFingerprint, at: url)
        var options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: prepared.description.targetMaxPixelSize,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        if prepared.description.decodesToHDR {
            options[kCGImageSourceDecodeRequest] = kCGImageSourceDecodeToHDR
        }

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
        try requireFingerprint(expectedFingerprint, at: url)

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
                    usesExtendedRange: image.contentHeadroom > 1
                )
            ),
            frame: RasterFrame(
                image: image,
                index: frameIndex,
                duration: duration
            ),
            effectiveMaxPixelSize: max(image.width, image.height)
        )
    }

    private static func requireFingerprint(_ expected: String, at url: URL) throws {
        guard FileContentFingerprint.make(for: url) == expected else {
            throw PresentationPreparationError.sourceChangedDuringPreparation
        }
    }

    private static func probeSource(_ url: URL, frameIndex: Int) throws -> SourceProbe {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [
            kCGImageSourceShouldCache: false,
        ] as CFDictionary) else {
            throw PresentationPreparationError.unreadable
        }
        let count = CGImageSourceGetCount(source)
        guard count > 0, frameIndex >= 0, frameIndex < count else {
            throw PresentationPreparationError.unsupported
        }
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
        return SourceProbe(
            pixelSize: size,
            typeIdentifier: CGImageSourceGetType(source) as String?,
            bitsPerComponent: Int(number(
                frameProperties?[kCGImagePropertyDepth]
                    ?? containerProperties?[kCGImagePropertyDepth]
            )),
            hasExtendedRangeAuxiliaryData: CGImageSourceCopyAuxiliaryDataInfoAtIndex(
                source,
                frameIndex,
                kCGImageAuxiliaryDataTypeHDRGainMap
            ) != nil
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
            temporalModel: RasterContainerTemporalPolicy.model(
                typeIdentifier: typeIdentifier,
                frameCount: count
            )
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
        let contentHeadroom = number(frameProperties?["Headroom" as CFString])
        return SourceDescription(
            geometry: .pixels(size),
            frameProperties: frameProperties,
            targetMaxPixelSize: sourceMaxPixelSize > 0
                ? min(maxPixelSize, sourceMaxPixelSize)
                : maxPixelSize,
            decodesToHDR: contentHeadroom > 1
        )
    }

    private static func number(_ value: Any?) -> CGFloat {
        (value as? NSNumber).map { CGFloat(truncating: $0) } ?? 0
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

enum RasterContainerTemporalPolicy {
    private static let animatedContainerTypes: Set<String> = [
        UTType.gif.identifier,
        UTType.png.identifier,
        UTType.webP.identifier,
        "public.heics",
        "public.avis",
    ]

    static func model(
        typeIdentifier: String?,
        frameCount: Int
    ) -> RasterTemporalModel {
        guard frameCount > 1 else { return .still }
        if typeIdentifier.map(animatedContainerTypes.contains) == true {
            return .animation(RasterFrameTimeline(count: frameCount))
        }
        return .pages(count: frameCount)
    }
}
