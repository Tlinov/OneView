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

    private func solidImage(color: NSColor) throws -> CGImage {
        let context = try #require(CGContext(
            data: nil,
            width: 40,
            height: 24,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(color.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 40, height: 24))
        return try #require(context.makeImage())
    }
}
