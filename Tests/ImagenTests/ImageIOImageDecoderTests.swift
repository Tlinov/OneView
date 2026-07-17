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

        let decoded = try await ImageIOImageDecoder().decode(url, maxPixelSize: 200)
        #expect(decoded.sourcePixelSize == CGSize(width: 800, height: 400))
        #expect(decoded.image.width == 200)
        #expect(decoded.image.height == 100)
        #expect(decoded.formatName == "PNG")
        #expect(decoded.decoderName == "ImageIO")

        let nativeSize = try await ImageIOImageDecoder().decode(url, maxPixelSize: 1600)
        #expect(nativeSize.image.width == 800)
        #expect(nativeSize.image.height == 400)
    }
}
