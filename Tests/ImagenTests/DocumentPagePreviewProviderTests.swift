import CoreGraphics
import Foundation
@testable import Imagen
import Testing

struct DocumentPagePreviewProviderTests {
    @Test func cancelledParentNeverReceivesALateThumbnail() async {
        let thumbnailer = BlockingThumbnailer()
        let provider = DocumentPagePreviewProvider(
            pipeline: ImagePipeline(decoders: [PreviewImageDecoder()]),
            thumbnailer: thumbnailer.render
        )
        let asset = ImageAsset(url: URL(fileURLWithPath: "/tmp/cancelled-page-preview.pdf"))
        let request = Task {
            await provider.image(for: asset, at: 0, maxPixelSize: 1)
        }
        #expect(thumbnailer.waitUntilStarted())

        request.cancel()
        thumbnailer.release()

        #expect(await request.value == nil)
    }
}

private final class BlockingThumbnailer: @unchecked Sendable {
    private let started = DispatchSemaphore(value: 0)
    private let releaseSignal = DispatchSemaphore(value: 0)

    func render(_ image: CGImage, _: Int) -> CGImage? {
        started.signal()
        releaseSignal.wait()
        return image
    }

    func waitUntilStarted() -> Bool {
        started.wait(timeout: .now() + 1) == .success
    }

    func release() {
        releaseSignal.signal()
    }
}

private struct PreviewImageDecoder: ImageDecoder {
    func decode(_: URL, frameIndex: Int, maxPixelSize _: Int) async throws -> DecodedImage {
        guard let context = CGContext(
            data: nil,
            width: 2,
            height: 2,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let image = context.makeImage() else {
            throw ImageDecodingError.renderingFailed
        }
        return DecodedImage(
            image: image,
            sourceGeometry: .pixels(CGSize(width: 2, height: 2)),
            formatName: "TEST",
            frameIndex: frameIndex,
            frameCount: 2,
            frameDuration: nil
        )
    }
}
