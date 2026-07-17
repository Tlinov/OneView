import CoreGraphics
import Foundation
@testable import Imagen
import Testing

struct ImagePipelineTests {
    @Test func fallsBackToTheNextDecoder() async throws {
        let pipeline = ImagePipeline(decoders: [FailingDecoder(), SuccessfulDecoder()])
        let asset = ImageAsset(url: URL(fileURLWithPath: "/tmp/example.rare"))

        let decoded = try await pipeline.decode(asset, maxPixelSize: 200)

        #expect(decoded.decoderName == "test-success")
    }

    @Test func exposesPrefetchedNeighborAsImmediatePreview() async {
        let pipeline = ImagePipeline(decoders: [SuccessfulDecoder()])
        let asset = ImageAsset(url: URL(fileURLWithPath: "/tmp/neighbor.png"))

        #expect(await pipeline.cachedPreview(asset) == nil)
        await pipeline.prefetch(asset)
        let preview = await pipeline.cachedPreview(asset)

        #expect(preview?.decoderName == "test-success")
        #expect(preview?.image.width == 2)
    }
}

private struct FailingDecoder: ImageDecoder {
    let name = "test-failure"
    func canDecode(_: URL) -> Bool {
        true
    }

    func decode(_: URL, maxPixelSize _: Int) async throws -> DecodedImage {
        throw ImageDecodingError.unsupported
    }
}

private struct SuccessfulDecoder: ImageDecoder {
    let name = "test-success"
    func canDecode(_: URL) -> Bool {
        true
    }

    func decode(_: URL, maxPixelSize _: Int) async throws -> DecodedImage {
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
            sourcePixelSize: CGSize(width: 2, height: 1),
            formatName: "TEST",
            frameCount: 1,
            colorProfile: nil,
            decoderName: name
        )
    }
}
