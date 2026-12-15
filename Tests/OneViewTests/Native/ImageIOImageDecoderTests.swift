import AppKit
import CoreImage
import ImageIO
@testable import OneView
import Testing
import UniformTypeIdentifiers

struct ImageIORasterDecoderTests {
    @Test func decodesAndDownsamplesARealPNG() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-test-\(UUID().uuidString).png")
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

        let decoded = try await ImageIORasterDecoder().decode(url, frameIndex: 0, maxPixelSize: 200)
        #expect(decoded.sourceGeometry == .pixels(CGSize(width: 800, height: 400)))
        #expect(decoded.image.width == 200)
        #expect(decoded.image.height == 100)
        #expect(decoded.formatName == "PNG")

        let nativeSize = try await ImageIORasterDecoder().decode(url, frameIndex: 0, maxPixelSize: 1600)
        #expect(nativeSize.image.width == 800)
        #expect(nativeSize.image.height == 400)
    }

    @Test func workingSetPolicyPublishesAndRendersTheEffectiveTier() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-working-set-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }
        let destination = try #require(CGImageDestinationCreateWithURL(
            url as CFURL,
            UTType.png.identifier as CFString,
            1,
            nil
        ))
        try CGImageDestinationAddImage(
            destination,
            sizedImage(width: 800, height: 400, color: .systemIndigo),
            nil
        )
        #expect(CGImageDestinationFinalize(destination))
        let budget = PresentationMemoryBudget(
            maximumRetainedBytes: 1024,
            maximumTransientBytes: 100 * 1024
        )
        let decoder = ImageIORasterDecoder(
            memoryBudget: budget,
            workingSetPolicy: RasterWorkingSetPolicy(maximumWorkingBytes: 100 * 1024)
        )

        let decoded = try await decoder.decode(url, frameIndex: 0, maxPixelSize: 800)

        #expect(decoded.effectiveMaxPixelSize < 800)
        #expect(max(decoded.image.width, decoded.image.height) == decoded.effectiveMaxPixelSize)
        #expect(await budget.snapshot().reservedBytes == 0)
    }

    @Test func decodesEveryAnimatedFrameAndItsTiming() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-animation-\(UUID().uuidString).gif")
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

        let decoded = try await ImageIORasterDecoder().decode(url, frameIndex: 1, maxPixelSize: 200)

        #expect(decoded.frameIndex == 1)
        #expect(decoded.frameCount == 2)
        #expect(decoded.isAnimated)
        #expect(!decoded.isPaginated)
        #expect(abs((decoded.frameDuration ?? 0) - 0.12) < 0.001)
    }

    @Test func containerTypeOwnsTemporalPhysicsWithoutFrameTimingEvidence() {
        #expect(
            RasterContainerTemporalPolicy.model(
                typeIdentifier: UTType.gif.identifier,
                frameCount: 2
            ) == .animation(RasterFrameTimeline(count: 2))
        )
        #expect(
            RasterContainerTemporalPolicy.model(
                typeIdentifier: UTType.tiff.identifier,
                frameCount: 2
            ) == .pages(count: 2)
        )
    }

    @Test func usesEachPageGeometryForDifferentlyShapedMultipageImages() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-pages-\(UUID().uuidString).tiff")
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

        let first = try await ImageIORasterDecoder().decode(url, frameIndex: 0, maxPixelSize: 800)
        let second = try await ImageIORasterDecoder().decode(url, frameIndex: 1, maxPixelSize: 800)

        #expect(first.sourceGeometry == .pixels(CGSize(width: 400, height: 300)))
        #expect(second.sourceGeometry == .pixels(CGSize(width: 180, height: 540)))
        #expect(second.frameCount == 2)
        #expect(second.isPaginated)
    }

    @Test func preservesHDRHeadroomAndKeepsSDRUntouched() async throws {
        let hdrURL = try HDRSampleImage.makeTemporaryPQHEIC()
        defer { try? FileManager.default.removeItem(at: hdrURL) }
        let hdr = try await ImageIORasterDecoder().decode(hdrURL, frameIndex: 0, maxPixelSize: 64)
        #expect(hdr.image.contentHeadroom > 1)

        let sdrURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-sdr-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: sdrURL) }
        let destination = try #require(CGImageDestinationCreateWithURL(
            sdrURL as CFURL,
            UTType.png.identifier as CFString,
            1,
            nil
        ))
        try CGImageDestinationAddImage(destination, sizedImage(width: 64, height: 40, color: .systemTeal), nil)
        #expect(CGImageDestinationFinalize(destination))
        let sdr = try await ImageIORasterDecoder().decode(sdrURL, frameIndex: 0, maxPixelSize: 64)
        #expect(sdr.image.contentHeadroom <= 1)
    }

    @Test func adaptiveAVIFPreservesHighlightsInTheDecodedPixels() async throws {
        let url = try fixtureURL("raster-fidelity-gain-map", extension: "avif")
        let decoded = try await ImageIORasterDecoder().decode(url, frameIndex: 0, maxPixelSize: 32)
        let image = CIImage(cgImage: decoded.image)
        let space = try #require(CGColorSpace(name: CGColorSpace.extendedLinearSRGB))
        let rowLength = decoded.image.width * 4
        var pixels = [Float](repeating: 0, count: rowLength * decoded.image.height)
        CIContext(options: [.useSoftwareRenderer: true]).render(
            image, toBitmap: &pixels, rowBytes: rowLength * MemoryLayout<Float>.stride,
            bounds: image.extent, format: .RGBAf, colorSpace: space
        )
        // In linear RGB, a neutral white above 1 requires actual HDR samples.
        #expect(stride(from: 0, to: pixels.count, by: 4).contains { offset in
            pixels[offset] > 1 && pixels[offset + 1] > 1 && pixels[offset + 2] > 1
        })
        #expect(decoded.container.colorMetadata.usesExtendedRange)
        #expect(decoded.image.contentHeadroom > 1)
    }

    @Test func animatedAVIFPlaysWithItsAuthoredTiming() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-avis-\(UUID().uuidString).avif")
        defer { try? FileManager.default.removeItem(at: url) }
        let bytes = try #require(Data(
            base64Encoded: Self.animatedAVIFFixture.replacingOccurrences(of: "\n", with: "")
        ))
        try bytes.write(to: url)

        let decoded = try await ImageIORasterDecoder().decode(url, frameIndex: 1, maxPixelSize: 64)

        #expect(decoded.frameCount == 2)
        #expect(decoded.isAnimated)
        #expect(!decoded.isPaginated)
        #expect(abs((decoded.frameDuration ?? 0) - 0.1) < 0.001)
    }

    /// Двухкадровый 16×16 AVIF-sequence (avifenc, 10 fps) — герметичная фикстура:
    /// ImageIO не умеет записывать public.avis самостоятельно.
    private static let animatedAVIFFixture = """
    AAAALGZ0eXBhdmlzAAAAAGF2aWZhdmlzbXNmMWlzbzhtaWYxbWlhZk1BMUEAAADrbWV0YQAAAAAAAAAhaGRscgAAAAAAAAAA
    cGljdAAAAAAAAAAAAAAAAAAAAAAOcGl0bQAAAAAAAQAAAB5pbG9jAAAAAEQAAAEAAQAAAAEAAAPlAAAAKQAAAChpaW5mAAAA
    AAABAAAAGmluZmUCAAAAAAEAAGF2MDFDb2xvcgAAAABqaXBycAAAAEtpcGNvAAAAFGlzcGUAAAAAAAAAEAAAABAAAAAQcGl4
    aQAAAAADCAgIAAAADGF2MUOBIAAAAAAAE2NvbHJuY2x4AAEAAgAGgAAAABdpcG1hAAAAAAAAAAEAAQQBAoMEAAACxm1vb3YA
    AAB4bXZoZAEAAAAAAAAA5oCUOwAAAADmgJQ7AAAACv//////////AAEAAAEAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAAAA
    AQAAAAAAAAAAAAAAAAAAQAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAEAAAJGdHJhawAAAGh0a2hkAQAAAQAAAADm
    gJQ7AAAAAOaAlDsAAAABAAAAAP//////////AAAAAAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAAAAAQAAAAAAAAAAAAAA
    AAAAQAAAAAAQAAAAEAAAAAAALGVkdHMAAAAkZWxzdAEAAAEAAAABAAAAAAAAAAIAAAAAAAAAAAABAAAAAAGqbWRpYQAAACxt
    ZGhkAQAAAAAAAADmgJQ7AAAAAOaAlDsAAAAKAAAAAAAAAAJVxAAAAAAAIWhkbHIAAAAAAAAAAHBpY3QAAAAAAAAAAAAAAAAA
    AAABVW1pbmYAAAAUdm1oZAAAAAEAAAAAAAAAAAAAACRkaW5mAAAAHGRyZWYAAAAAAAAAAQAAAAx1cmwgAAAAAQAAARVzdGJs
    AAAAlXN0c2QAAAAAAAAAAQAAAIVhdjAxAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAAAABAAEABIAAAASAAAAAAAAAABCkFPTSBD
    b2RpbmcAAAAAAAAAAAAAAAAAAAAAAAAAAAAAGP//AAAADGF2MUOBIAAAAAAAE2NvbHJuY2x4AAEAAgAGgAAAABBjY3N0AAAA
    AHwAAAAAAAAYc3R0cwAAAAAAAAABAAAAAgAAAAEAAAAcc3RzYwAAAAAAAAABAAAAAQAAAAIAAAABAAAAHHN0c3oAAAAAAAAA
    AAAAAAIAAAApAAAAPgAAABRzdGNvAAAAAAAAAAEAAAPlAAAAFHN0c3MAAAAAAAAAAQAAAAEAAABvbWRhdBIACgwgAAABn/m1
    8kBAgaQyFxAAqgAggggkEEg5UJ82XrDPzEqslZnAEgAyOjADgID9+HqoAOOOOJBAKAACEpyIwNx1hs+4HiMF5//HhMnix2OM
    9n8goTgdedXYvswdGMQpsBmHfho=
    """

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
