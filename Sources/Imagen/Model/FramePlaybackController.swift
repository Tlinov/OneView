import Foundation

@MainActor
final class FramePlaybackController {
    private let clock = ContinuousClock()
    private var advanceTask: Task<Void, Never>?
    private var prefetchTask: Task<Void, Never>?
    private(set) var nextDeadline: ContinuousClock.Instant?

    /// Кадры анимации идут по цепочке дедлайнов, а не «длительность после
    /// декода»: медленный кадр не сдвигает все последующие, а опоздание не
    /// копит долг и не выливается в очередь догоняющих кадров.
    nonisolated static func frameDeadline(
        previous: ContinuousClock.Instant?,
        now: ContinuousClock.Instant,
        duration: Duration
    ) -> ContinuousClock.Instant {
        max((previous ?? now) + duration, now)
    }

    func schedule(
        asset: ImageAsset,
        decode: RasterDecode,
        maxPixelSize: Int,
        pipeline: RasterPipeline,
        advance: @escaping @MainActor (Int) -> Void
    ) {
        advanceTask?.cancel()
        prefetchTask?.cancel()
        guard decode.container.isAnimated, let duration = decode.frame.duration else {
            nextDeadline = nil
            return
        }

        let nextFrameIndex = (decode.frame.index + 1) % decode.container.frameCount
        prefetchTask = Task {
            await pipeline.prefetch(
                asset,
                frameIndex: nextFrameIndex,
                maxPixelSize: maxPixelSize
            )
        }
        let deadline = Self.frameDeadline(
            previous: nextDeadline,
            now: clock.now,
            duration: .seconds(duration)
        )
        nextDeadline = deadline
        advanceTask = Task { [clock] in
            try? await clock.sleep(until: deadline)
            guard !Task.isCancelled else { return }
            advance(nextFrameIndex)
        }
    }

    /// Автоматический переход уже израсходовал текущий таймер, но его deadline
    /// остаётся началом следующего интервала. Prefetch целевого кадра также
    /// продолжает жить и коалесцируется с видимой загрузкой.
    func beginAutomaticFrameTransition() {
        advanceTask?.cancel()
        advanceTask = nil
    }

    func cancel() {
        advanceTask?.cancel()
        prefetchTask?.cancel()
        advanceTask = nil
        prefetchTask = nil
        nextDeadline = nil
    }
}
