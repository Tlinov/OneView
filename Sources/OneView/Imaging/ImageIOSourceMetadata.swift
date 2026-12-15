import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Only immutable metadata crosses the wait for memory. ImageIO objects
/// and auxiliary image buffers are released before the request can queue.
struct ImageIOSourceMetadata {
    let pixelSize: CGSize
    let typeIdentifier: String?
    let bitsPerComponent: Int
    let bandFormat: RasterBandFormat?
    let decodesToHDR: Bool
    let frameCount: Int
    let temporalModel: RasterTemporalModel
    let duration: TimeInterval?

    init(url: URL, frameIndex: Int) throws {
        let source = try Self.open(url)
        frameCount = CGImageSourceGetCount(source)
        guard (0 ..< frameCount).contains(frameIndex) else {
            throw PresentationPreparationError.unsupported
        }
        let frame = CGImageSourceCopyPropertiesAtIndex(source, frameIndex, nil) as? [CFString: Any]
        // Some RAW readers parse the entire header again for container properties.
        let needsContainer = frame?[kCGImagePropertyPixelWidth] == nil
            || frame?[kCGImagePropertyPixelHeight] == nil
            || frame?[kCGImagePropertyDepth] == nil
        let container = needsContainer ? CGImageSourceCopyProperties(source, nil) as? [CFString: Any] : nil
        let width = Self.number(frame?[kCGImagePropertyPixelWidth] ?? container?[kCGImagePropertyPixelWidth])
        let height = Self.number(frame?[kCGImagePropertyPixelHeight] ?? container?[kCGImagePropertyPixelHeight])
        let orientation = Int(Self.number(frame?[kCGImagePropertyOrientation]))
        pixelSize = (5 ... 8).contains(orientation)
            ? CGSize(width: height, height: width)
            : CGSize(width: width, height: height)
        typeIdentifier = CGImageSourceGetType(source) as String?
        bitsPerComponent = Int(Self.number(frame?[kCGImagePropertyDepth] ?? container?[kCGImagePropertyDepth]))
        // An adaptive image can have an SDR primary image and no Headroom
        // property. ImageIO exposes ISO and Apple gain maps under distinct keys.
        decodesToHDR = Self.number(frame?["Headroom" as CFString]) > 1
            || CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, frameIndex, kCGImageAuxiliaryDataTypeISOGainMap) != nil
            || CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, frameIndex, kCGImageAuxiliaryDataTypeHDRGainMap) != nil
        bandFormat = if frameCount == 1, bitsPerComponent == 8, !decodesToHDR, orientation == 0 || orientation == 1 {
            RasterBandFormat(identifier: typeIdentifier, properties: frame)
        } else {
            nil
        }
        temporalModel = RasterContainerTemporalPolicy.model(typeIdentifier: typeIdentifier, frameCount: frameCount)
        duration = if case .animation = temporalModel {
            Self.frameDuration(frame) ?? 0.1
        } else {
            nil
        }
    }

    static func open(_ url: URL) throws -> CGImageSource {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [
            kCGImageSourceShouldCache: false,
        ] as CFDictionary) else {
            throw PresentationPreparationError.unreadable
        }
        return source
    }

    private static func number(_ value: Any?) -> CGFloat {
        (value as? NSNumber).map { CGFloat(truncating: $0) } ?? 0
    }

    private static func frameDuration(_ properties: [CFString: Any]?) -> TimeInterval? {
        func delay(_ format: CFString, _ unclamped: CFString, _ clamped: CFString) -> TimeInterval? {
            guard let dictionary = properties?[format] as? [CFString: Any],
                  let value = dictionary[unclamped] ?? dictionary[clamped]
            else { return nil }
            return max(TimeInterval(number(value)), 0.02)
        }
        return delay(kCGImagePropertyGIFDictionary, kCGImagePropertyGIFUnclampedDelayTime, kCGImagePropertyGIFDelayTime)
            ?? delay(
                kCGImagePropertyPNGDictionary, kCGImagePropertyAPNGUnclampedDelayTime, kCGImagePropertyAPNGDelayTime
            )
            ?? delay(
                kCGImagePropertyWebPDictionary, kCGImagePropertyWebPUnclampedDelayTime, kCGImagePropertyWebPDelayTime
            )
            ?? delay(
                kCGImagePropertyHEICSDictionary, kCGImagePropertyHEICSUnclampedDelayTime, kCGImagePropertyHEICSDelayTime
            )
            ?? delay(
                kCGImagePropertyAVISDictionary, kCGImagePropertyHEICSUnclampedDelayTime, kCGImagePropertyHEICSDelayTime
            )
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
