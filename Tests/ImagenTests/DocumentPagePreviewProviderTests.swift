import CoreGraphics
import Foundation
@testable import Imagen
import Testing

struct DocumentPagePreviewProviderTests {
    @Test func pageRailDecodeUsesExplicitUtilityPriority() async {
        let recorder = PreviewPriorityRecorder()
        let provider = DocumentPagePreviewProvider(
            pipeline: ImagePipeline(decoders: [
                PriorityPreviewImageDecoder(recorder: recorder),
            ])
        )
        let asset = ImageAsset(url: URL(fileURLWithPath: "/tmp/priority-page-preview.pdf"))

        _ = await provider.image(for: asset, at: 0, maxPixelSize: 160)

        #expect(await recorder.priority == .utility)
    }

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

private actor PreviewPriorityRecorder {
    private(set) var priority: TaskPriority?

    func record(_ priority: TaskPriority) {
        self.priority = priority
    }
}

private struct PriorityPreviewImageDecoder: ImageDecoder {
    let recorder: PreviewPriorityRecorder

    func decode(_: URL, frameIndex: Int, maxPixelSize _: Int) async throws -> DecodedImage {
        try await decode(ImageDecodeRequest(
            url: URL(fileURLWithPath: "/tmp/priority"),
            frameIndex: frameIndex,
            maxPixelSize: 2,
            priority: Task.currentPriority
        ))
    }

    func decode(_ request: ImageDecodeRequest) async throws -> DecodedImage {
        await recorder.record(request.priority)
        return try await PreviewImageDecoder().decode(
            request.url,
            frameIndex: request.frameIndex,
            maxPixelSize: 2
        )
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
