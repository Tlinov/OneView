import Foundation

/// One raster presentation owns both its observable authored-time state and
/// the deadline/prefetch mechanism that advances that state.
@MainActor
package final class RasterPlaybackSession {
    package let playback: AnimationPlayback

    private let framePlayback: FramePlaybackController
    private(set) var isInvalidated = false

    package convenience init(autoplay: Bool) {
        self.init(
            autoplay: autoplay,
            playback: AnimationPlayback(),
            framePlayback: FramePlaybackController()
        )
    }

    init(
        autoplay: Bool,
        playback: AnimationPlayback,
        framePlayback: FramePlaybackController
    ) {
        self.playback = playback
        self.framePlayback = framePlayback
        playback.setPlaying(autoplay)
    }

    package var isPlaying: Bool {
        playback.isPlaying
    }

    package var frameIndex: Int {
        playback.frameIndex
    }

    package var targetFrameIndex: Int {
        playback.targetFrameIndex
    }

    package var visibleFrame: RasterFrame? {
        playback.frame
    }

    package func accept(_ frame: RasterFrame) {
        guard !isInvalidated else { return }
        playback.accept(frame: frame)
    }

    package func retarget(_ index: Int) {
        guard !isInvalidated else { return }
        playback.retarget(index)
    }

    package func toggle() {
        guard !isInvalidated else { return }
        setPlaying(!isPlaying)
    }

    package func setPlaying(_ isPlaying: Bool) {
        guard !isInvalidated else { return }
        playback.setPlaying(isPlaying)
        if !isPlaying { framePlayback.cancel() }
    }

    package func schedule(
        asset: ImageAsset,
        decode: RasterDecode,
        maxPixelSize: Int,
        pipeline: RasterPipeline,
        advance: @escaping @MainActor (Int) -> Void
    ) {
        guard !isInvalidated, isPlaying else { return }
        framePlayback.schedule(
            asset: asset,
            decode: decode,
            maxPixelSize: maxPixelSize,
            pipeline: pipeline,
            advance: advance
        )
    }

    package func beginAutomaticFrameTransition() {
        guard !isInvalidated else { return }
        framePlayback.beginAutomaticFrameTransition()
    }

    package func cancelScheduledFrame() {
        guard !isInvalidated else { return }
        framePlayback.cancel()
    }

    package func pauseForTransition() {
        setPlaying(false)
    }

    package func invalidate() {
        guard !isInvalidated else { return }
        playback.setPlaying(false)
        framePlayback.cancel()
        isInvalidated = true
    }
}
