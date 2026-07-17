import CoreGraphics
import Foundation
@testable import Imagen
import Testing

struct ImagePipelineTests {
    @Test func fallsBackToTheNextDecoder() async throws {
        let pipeline = ImagePipeline(decoders: [FailingDecoder(), SuccessfulDecoder()])
        let asset = ImageAsset(url: URL(fileURLWithPath: "/tmp/example.rare"))

        let decoded = try await pipeline.decode(asset, frameIndex: 0, maxPixelSize: 200)

        #expect(decoded.formatName == "TEST")
    }

    @Test func exposesPrefetchedNeighborAsImmediatePreview() async {
        let pipeline = ImagePipeline(decoders: [SuccessfulDecoder()])
        let asset = ImageAsset(url: URL(fileURLWithPath: "/tmp/neighbor.png"))

        #expect(await pipeline.cachedPreview(asset) == nil)
        await pipeline.prefetch(asset)
        let preview = await pipeline.cachedPreview(asset)

        #expect(preview?.formatName == "TEST")
        #expect(preview?.image.width == 2)
    }

    @Test func coalescesIdenticalConcurrentDecodes() async throws {
        let counter = DecodeCounter()
        let pipeline = ImagePipeline(decoders: [CountingDecoder(counter: counter)])
        let asset = ImageAsset(url: URL(fileURLWithPath: "/tmp/shared.tiff"))

        let first = Task { try await pipeline.decode(asset, frameIndex: 0, maxPixelSize: 2048) }
        let second = Task { try await pipeline.decode(asset, frameIndex: 0, maxPixelSize: 2048) }
        _ = try await (first.value, second.value)

        #expect(await counter.value == 1)
    }

    @Test func keepsFramesAsDistinctCacheEntries() async throws {
        let pipeline = ImagePipeline(decoders: [SuccessfulDecoder()])
        let asset = ImageAsset(url: URL(fileURLWithPath: "/tmp/pages.tiff"))

        let first = try await pipeline.decode(asset, frameIndex: 0, maxPixelSize: 200)
        let second = try await pipeline.decode(asset, frameIndex: 1, maxPixelSize: 200)

        #expect(first.frameIndex == 0)
        #expect(second.frameIndex == 1)
    }
}

private actor DecodeCounter {
    private(set) var value = 0

    func record() async throws {
        value += 1
        try await Task.sleep(for: .milliseconds(20))
    }
}

private struct CountingDecoder: ImageDecoder {
    let counter: DecodeCounter

    func canDecode(_: URL) -> Bool {
        true
    }

    func decode(_ url: URL, frameIndex: Int, maxPixelSize: Int) async throws -> DecodedImage {
        try await counter.record()
        return try await SuccessfulDecoder().decode(
            url,
            frameIndex: frameIndex,
            maxPixelSize: maxPixelSize
        )
    }
}

private struct FailingDecoder: ImageDecoder {
    func canDecode(_: URL) -> Bool {
        true
    }

    func decode(_: URL, frameIndex _: Int, maxPixelSize _: Int) async throws -> DecodedImage {
        throw ImageDecodingError.unsupported
    }
}

private struct SuccessfulDecoder: ImageDecoder {
    func canDecode(_: URL) -> Bool {
        true
    }

    func decode(_: URL, frameIndex: Int, maxPixelSize _: Int) async throws -> DecodedImage {
        let context = CGContext(
            data: nil,
            width: 2,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        return DecodedImage(
            image: context.makeImage()!,
            sourceGeometry: .pixels(CGSize(width: 2, height: 1)),
            formatName: "TEST",
            frameIndex: frameIndex,
            frameCount: 1,
            frameDuration: nil
        )
    }
}
