import AppKit
@preconcurrency import AVFoundation
import CoreMedia
import CoreText
import Foundation
import ImageIO
@testable import OneView
@preconcurrency import PDFKit
import Testing
import UniformTypeIdentifiers
@preconcurrency import WebKit

@Suite(
    .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["ONEVIEW_FIDELITY_EVIDENCE"] == "1")
)
struct PresentationFidelityRasterEvidenceTests {
    @Test func colorAlphaOrientationBackingScaleLargeSourceAndRasterTimeStayExact() async throws {
        let p3URL = try makeDisplayP3AlphaPNG()
        let oriented = try makeOrientedJPEG()
        let large = try makeSparse100MPTIFF()
        let apng = try makeAnimatedRaster(type: .png, delay: 0.08)
        let webP = try fixtureURL("raster-fidelity-animated", extension: "webp")
        defer {
            for url in [p3URL, oriented, large, apng] {
                try? FileManager.default.removeItem(at: url)
            }
        }
        let decoder = ImageIORasterDecoder()

        let p3Decode = try await decoder.decode(p3URL, frameIndex: 0, maxPixelSize: 2)
        #expect(p3Decode.image.colorSpace?.name == CGColorSpace.displayP3)
        #expect(p3Decode.container.colorMetadata.colorSpaceName == CGColorSpace.displayP3 as String)
        let p3Alpha = try alphaBytes(of: p3Decode.image)
        #expect(p3Alpha == [255, 0])

        let orientedDecode = try await decoder.decode(oriented, frameIndex: 0, maxPixelSize: 40)
        #expect(orientedDecode.sourceGeometry == .pixels(CGSize(width: 20, height: 40)))
        #expect(orientedDecode.image.width == 20)
        #expect(orientedDecode.image.height == 40)

        let oneX = try render(p3Decode.image, logicalSize: CGSize(width: 2, height: 1), scale: 1)
        let twoX = try render(p3Decode.image, logicalSize: CGSize(width: 2, height: 1), scale: 2)
        #expect(oneX.width == 2)
        #expect(oneX.height == 1)
        #expect(twoX.width == 4)
        #expect(twoX.height == 2)
        let oneXAlpha = try alphaBytes(of: oneX)
        let twoXAlpha = try alphaBytes(of: twoX)
        #expect(oneXAlpha.first == 255)
        #expect(twoXAlpha.first == 255)

        let largeDecode = try await decoder.decode(large, frameIndex: 0, maxPixelSize: 512)
        #expect(largeDecode.sourceGeometry == .pixels(CGSize(width: 10000, height: 10000)))
        #expect(max(largeDecode.image.width, largeDecode.image.height) == 512)
        #expect(largeDecode.effectiveMaxPixelSize == 512)

        let apngDecode = try await decoder.decode(apng, frameIndex: 1, maxPixelSize: 64)
        #expect(apngDecode.frameCount == 2)
        #expect(abs((apngDecode.frameDuration ?? 0) - 0.08) < 0.001)
        let webPDecode = try await decoder.decode(webP, frameIndex: 1, maxPixelSize: 64)
        #expect(webPDecode.frameCount == 2)
        #expect(abs((webPDecode.frameDuration ?? 0) - 0.09) < 0.001)
    }

    @Test func adaptiveGainMapAndHLGCarryTheirAuthoredDynamicRange() async throws {
        let gainMapURL = try fixtureURL("raster-fidelity-gain-map", extension: "avif")
        let gainMapData = try Data(contentsOf: gainMapURL, options: .mappedIfSafe)
        #expect(gainMapData.range(of: Data("tmap".utf8)) != nil)
        #expect(gainMapData.range(of: Data("GMap".utf8)) != nil)
        let gainMapSource = try #require(CGImageSourceCreateWithURL(gainMapURL as CFURL, nil))
        let gainProperties = try #require(
            CGImageSourceCopyPropertiesAtIndex(gainMapSource, 0, nil) as? [String: Any]
        )
        #expect((gainProperties["Headroom"] as? NSNumber)?.doubleValue ?? 0 > 1)
        let gainDecode = try await ImageIORasterDecoder().decode(
            gainMapURL,
            frameIndex: 0,
            maxPixelSize: 32
        )
        #expect(gainDecode.container.colorMetadata.bitsPerComponent == 10)
        #expect(gainDecode.container.colorMetadata.usesExtendedRange)
        #expect(gainDecode.image.contentHeadroom > 1)
        #expect(gainDecode.image.colorSpace?.name == CGColorSpace.itur_2100_PQ)
        #expect(max(gainDecode.image.width, gainDecode.image.height) == 32)

        let hlgURL = try fixtureURL("raster-fidelity-hlg", extension: "avif")
        let hlgDecode = try await ImageIORasterDecoder().decode(
            hlgURL,
            frameIndex: 0,
            maxPixelSize: 64
        )
        #expect(hlgDecode.image.contentHeadroom > 1)
        #expect(hlgDecode.image.colorSpace?.name == CGColorSpace.itur_2100_HLG)
        #expect(hlgDecode.container.colorMetadata.bitsPerComponent == 10)
    }

    private func makeDisplayP3AlphaPNG() throws -> URL {
        let url = temporaryURL(extension: "png")
        let bytes = Data([255, 0, 0, 255, 0, 255, 0, 0])
        let provider = try #require(CGDataProvider(data: bytes as CFData))
        let colorSpace = try #require(CGColorSpace(name: CGColorSpace.displayP3))
        let image = try #require(CGImage(
            width: 2,
            height: 1,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: 8,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        ))
        let destination = try #require(CGImageDestinationCreateWithURL(
            url as CFURL,
            UTType.png.identifier as CFString,
            1,
            nil
        ))
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw PresentationPreparationError.renderingFailed
        }
        return url
    }

    private func makeOrientedJPEG() throws -> URL {
        let url = temporaryURL(extension: "jpg")
        let image = try solidImage(width: 40, height: 20, color: .systemOrange)
        let destination = try #require(CGImageDestinationCreateWithURL(
            url as CFURL,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ))
        CGImageDestinationAddImage(
            destination,
            image,
            [kCGImagePropertyOrientation: 6] as CFDictionary
        )
        guard CGImageDestinationFinalize(destination) else {
            throw PresentationPreparationError.renderingFailed
        }
        return url
    }

    private func makeAnimatedRaster(type: UTType, delay: Double) throws -> URL {
        let url = temporaryURL(extension: type.preferredFilenameExtension ?? "image")
        let destination = try #require(CGImageDestinationCreateWithURL(
            url as CFURL,
            type.identifier as CFString,
            2,
            nil
        ))
        let properties: [CFString: Any] = [
            kCGImagePropertyPNGDictionary: [
                kCGImagePropertyAPNGUnclampedDelayTime: delay,
            ],
        ]
        try CGImageDestinationAddImage(
            destination,
            solidImage(width: 40, height: 24, color: .systemRed),
            properties as CFDictionary
        )
        try CGImageDestinationAddImage(
            destination,
            solidImage(width: 40, height: 24, color: .systemBlue),
            properties as CFDictionary
        )
        guard CGImageDestinationFinalize(destination) else {
            throw PresentationPreparationError.renderingFailed
        }
        return url
    }

    private func makeSparse100MPTIFF() throws -> URL {
        let width: UInt32 = 10000
        let height: UInt32 = 10000
        let rowBytes = Int((width + 7) / 8)
        let pixelBytes = rowBytes * Int(height)
        let entryCount: UInt16 = 9
        let dataOffset = UInt32(8 + 2 + Int(entryCount) * 12 + 4)
        var header = Data()
        header.append(contentsOf: [0x49, 0x49])
        header.appendLittleEndian(UInt16(42))
        header.appendLittleEndian(UInt32(8))
        header.appendLittleEndian(entryCount)
        header.appendTIFFEntry(tag: 256, type: 4, count: 1, value: width)
        header.appendTIFFEntry(tag: 257, type: 4, count: 1, value: height)
        header.appendTIFFEntry(tag: 258, type: 3, count: 1, value: 1)
        header.appendTIFFEntry(tag: 259, type: 3, count: 1, value: 1)
        header.appendTIFFEntry(tag: 262, type: 3, count: 1, value: 1)
        header.appendTIFFEntry(tag: 273, type: 4, count: 1, value: dataOffset)
        header.appendTIFFEntry(tag: 277, type: 3, count: 1, value: 1)
        header.appendTIFFEntry(tag: 278, type: 4, count: 1, value: height)
        header.appendTIFFEntry(tag: 279, type: 4, count: 1, value: UInt32(pixelBytes))
        header.appendLittleEndian(UInt32(0))
        #expect(header.count == Int(dataOffset))

        let url = temporaryURL(extension: "tiff")
        try header.write(to: url)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(dataOffset) + UInt64(pixelBytes))
        try handle.close()
        return url
    }

    private func render(_ image: CGImage, logicalSize: CGSize, scale: CGFloat) throws -> CGImage {
        let width = Int(logicalSize.width * scale)
        let height = Int(logicalSize.height * scale)
        let context = try #require(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.scaleBy(x: scale, y: scale)
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(origin: .zero, size: logicalSize))
        return try #require(context.makeImage())
    }

    private func alphaBytes(of image: CGImage) throws -> [UInt8] {
        let bytesPerRow = image.width * 4
        var data = Data(count: bytesPerRow * image.height)
        let rendered = data.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(
                data: bytes.baseAddress,
                width: image.width,
                height: image.height,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        guard rendered else { throw PresentationPreparationError.renderingFailed }
        return stride(from: 3, to: data.count, by: 4).map { data[$0] }
    }

    private func solidImage(width: Int, height: Int, color: NSColor) throws -> CGImage {
        let context = try #require(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(color.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try #require(context.makeImage())
    }

    private func temporaryURL(extension pathExtension: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-raster-fidelity-\(UUID().uuidString)")
            .appendingPathExtension(pathExtension)
    }
}
