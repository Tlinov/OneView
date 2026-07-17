import Foundation

@MainActor
final class FramePlaybackController {
    private var advanceTask: Task<Void, Never>?
    private var prefetchTask: Task<Void, Never>?

    func schedule(
        asset: ImageAsset,
        frame: DecodedImage,
        maxPixelSize: Int,
        pipeline: ImagePipeline,
        advance: @escaping @MainActor (Int) -> Void
    ) {
        cancel()
        guard frame.isAnimated, let duration = frame.frameDuration else { return }

        let nextFrameIndex = (frame.frameIndex + 1) % frame.frameCount
        prefetchTask = Task {
            await pipeline.prefetch(
                asset,
                frameIndex: nextFrameIndex,
                maxPixelSize: maxPixelSize
            )
        }
        advanceTask = Task {
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled else { return }
            advance(nextFrameIndex)
        }
    }

    func cancel() {
        advanceTask?.cancel()
        prefetchTask?.cancel()
        advanceTask = nil
        prefetchTask = nil
    }
}
