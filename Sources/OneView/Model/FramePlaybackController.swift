import Foundation
import OSLog

@MainActor
final class FramePlaybackController {
    private let clock = ContinuousClock()
    private var advanceTask: Task<Void, Never>?
    private var prefetchTask: Task<Void, Never>?
    private(set) var nextDeadline: ContinuousClock.Instant?
    private var deadlineInterval: OSSignpostIntervalState?

    isolated deinit { cancel() }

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
        prefetchTask?.cancel()
        guard decode.container.isAnimated, let duration = decode.frame.duration else {
            cancel()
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
        // A refinement of the visible frame can improve its neighbor, but
        // does not restart this frame's clock. A real advance consumes the
        // timer in beginAutomaticFrameTransition before scheduling again.
        guard advanceTask == nil else { return }
        let deadline = Self.frameDeadline(
            previous: nextDeadline,
            now: clock.now,
            duration: .seconds(duration)
        )
        nextDeadline = deadline
        deadlineInterval = PresentationInstrumentation.signposter.beginInterval(
            "PlaybackDeadline",
            id: PresentationInstrumentation.signposter.makeSignpostID()
        )
        advanceTask = Task { [weak self, clock] in
            try? await clock.sleep(until: deadline)
            guard let self, !Task.isCancelled else { return }
            finishDeadlineInterval()
            advance(nextFrameIndex)
        }
    }

    /// Автоматический переход уже израсходовал текущий таймер, но его deadline
    /// остаётся началом следующего интервала. Prefetch целевого кадра также
    /// продолжает жить и коалесцируется с видимой загрузкой.
    func beginAutomaticFrameTransition() {
        finishDeadlineInterval()
        advanceTask?.cancel()
        advanceTask = nil
    }

    func cancel() {
        finishDeadlineInterval()
        advanceTask?.cancel()
        prefetchTask?.cancel()
        advanceTask = nil
        prefetchTask = nil
        nextDeadline = nil
    }

    private func finishDeadlineInterval() {
        guard let deadlineInterval else { return }
        PresentationInstrumentation.signposter.endInterval(
            "PlaybackDeadline",
            deadlineInterval
        )
        self.deadlineInterval = nil
    }
}
