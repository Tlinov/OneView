import AppKit
import ImageIO
@testable import Imagen
import Testing
import UniformTypeIdentifiers

struct ImageIOImageDecoderTests {
    @Test func decodesAndDownsamplesARealPNG() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("imagen-test-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = try #require(CGContext(
            data: nil,
            width: 800,
            height: 400,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(NSColor.systemOrange.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 800, height: 400))

        let destination = CGImageDestinationCreateWithURL(
            url as CFURL,
            UTType.png.identifier as CFString,
            1,
            nil
        )!
        try CGImageDestinationAddImage(destination, #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(destination))

        let decoded = try await ImageIOImageDecoder().decode(url, frameIndex: 0, maxPixelSize: 200)
        #expect(decoded.sourceGeometry == .pixels(CGSize(width: 800, height: 400)))
        #expect(decoded.image.width == 200)
        #expect(decoded.image.height == 100)
        #expect(decoded.formatName == "PNG")

        let nativeSize = try await ImageIOImageDecoder().decode(url, frameIndex: 0, maxPixelSize: 1600)
        #expect(nativeSize.image.width == 800)
        #expect(nativeSize.image.height == 400)
    }

    @Test func decodesEveryAnimatedFrameAndItsTiming() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("imagen-animation-\(UUID().uuidString).gif")
        defer { try? FileManager.default.removeItem(at: url) }

        let destination = try #require(CGImageDestinationCreateWithURL(
            url as CFURL,
            UTType.gif.identifier as CFString,
            2,
            nil
        ))
        let frameProperties: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFUnclampedDelayTime: 0.12,
            ],
        ]
        try CGImageDestinationAddImage(destination, solidImage(color: .systemRed), frameProperties as CFDictionary)
        try CGImageDestinationAddImage(destination, solidImage(color: .systemBlue), frameProperties as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))

        let decoded = try await ImageIOImageDecoder().decode(url, frameIndex: 1, maxPixelSize: 200)

        #expect(decoded.frameIndex == 1)
        #expect(decoded.frameCount == 2)
        #expect(decoded.isAnimated)
        #expect(!decoded.isPaginated)
        #expect(abs((decoded.frameDuration ?? 0) - 0.12) < 0.001)
    }

    @Test func usesEachPageGeometryForDifferentlyShapedMultipageImages() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("imagen-pages-\(UUID().uuidString).tiff")
        defer { try? FileManager.default.removeItem(at: url) }

        let destination = try #require(CGImageDestinationCreateWithURL(
            url as CFURL,
            UTType.tiff.identifier as CFString,
            2,
            nil
        ))
        try CGImageDestinationAddImage(
            destination,
            sizedImage(width: 400, height: 300, color: .systemRed),
            nil
        )
        try CGImageDestinationAddImage(
            destination,
            sizedImage(width: 180, height: 540, color: .systemBlue),
            nil
        )
        #expect(CGImageDestinationFinalize(destination))

        let first = try await ImageIOImageDecoder().decode(url, frameIndex: 0, maxPixelSize: 800)
        let second = try await ImageIOImageDecoder().decode(url, frameIndex: 1, maxPixelSize: 800)

        #expect(first.sourceGeometry == .pixels(CGSize(width: 400, height: 300)))
        #expect(second.sourceGeometry == .pixels(CGSize(width: 180, height: 540)))
        #expect(second.frameCount == 2)
        #expect(second.isPaginated)
    }

    @Test func preservesHDRHeadroomAndKeepsSDRUntouched() async throws {
        let hdrURL = try HDRSampleImage.makeTemporaryPQHEIC()
        defer { try? FileManager.default.removeItem(at: hdrURL) }
        let hdr = try await ImageIOImageDecoder().decode(hdrURL, frameIndex: 0, maxPixelSize: 64)
        #expect(hdr.image.contentHeadroom > 1)

        let sdrURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("imagen-sdr-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: sdrURL) }
        let destination = try #require(CGImageDestinationCreateWithURL(
            sdrURL as CFURL,
            UTType.png.identifier as CFString,
            1,
            nil
        ))
        try CGImageDestinationAddImage(destination, sizedImage(width: 64, height: 40, color: .systemTeal), nil)
        #expect(CGImageDestinationFinalize(destination))
        let sdr = try await ImageIOImageDecoder().decode(sdrURL, frameIndex: 0, maxPixelSize: 64)
        #expect(sdr.image.contentHeadroom <= 1)
    }

    private func solidImage(color: NSColor) throws -> CGImage {
        try sizedImage(width: 40, height: 24, color: color)
    }

    private func sizedImage(width: Int, height: Int, color: NSColor) throws -> CGImage {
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
}
