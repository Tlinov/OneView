import Foundation

/// One raster presentation owns both its observable authored-time state and
/// the deadline/prefetch mechanism that advances that state.
@MainActor
final class RasterPlaybackSession {
    let playback: AnimationPlayback

    private let framePlayback: FramePlaybackController
    private(set) var isInvalidated = false

    init(
        autoplay: Bool,
        playback: AnimationPlayback = AnimationPlayback(),
        framePlayback: FramePlaybackController = FramePlaybackController()
    ) {
        self.playback = playback
        self.framePlayback = framePlayback
        playback.setPlaying(autoplay)
    }

    var isPlaying: Bool {
        playback.isPlaying
    }

    var frameIndex: Int {
        playback.frameIndex
    }

    var targetFrameIndex: Int {
        playback.targetFrameIndex
    }

    var visibleFrame: RasterFrame? {
        playback.frame
    }

    func accept(_ frame: RasterFrame) {
        guard !isInvalidated else { return }
        playback.accept(frame: frame)
    }

    func retarget(_ index: Int) {
        guard !isInvalidated else { return }
        playback.retarget(index)
    }

    func toggle() {
        guard !isInvalidated else { return }
        setPlaying(!isPlaying)
    }

    func setPlaying(_ isPlaying: Bool) {
        guard !isInvalidated else { return }
        playback.setPlaying(isPlaying)
        if !isPlaying { framePlayback.cancel() }
    }

    func schedule(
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

    func beginAutomaticFrameTransition() {
        guard !isInvalidated else { return }
        framePlayback.beginAutomaticFrameTransition()
    }

    func cancelScheduledFrame() {
        guard !isInvalidated else { return }
        framePlayback.cancel()
    }

    func pauseForTransition() {
        setPlaying(false)
    }

    func invalidate() {
        guard !isInvalidated else { return }
        playback.setPlaying(false)
        framePlayback.cancel()
        isInvalidated = true
    }
}

extension ViewerModel {
    var currentAnimatedRasterPresentation: RasterPresentation? {
        guard pendingAsset == nil,
              case let .presented(asset, .raster(presentation)) = state,
              selectedAsset?.id == asset.id,
              presentation.container.isAnimated
        else { return nil }
        return presentation
    }

    var rasterTargetFrameIndex: Int {
        currentAnimatedRasterPresentation?.playbackSession.targetFrameIndex
            ?? frameTargetIndex
    }

    func visibleFrameIndex(in presentation: RasterPresentation) -> Int {
        visibleDecode(in: presentation).frame.index
    }

    func visibleDecode(in presentation: RasterPresentation) -> RasterDecode {
        let frame = presentation.container.isAnimated
            ? presentation.playbackSession.visibleFrame ?? presentation.frame
            : presentation.frame
        return RasterDecode(container: presentation.container, frame: frame)
    }

    func rasterPlaybackSession(
        for asset: ImageAsset,
        autoplay: Bool
    ) -> RasterPlaybackSession {
        guard pendingAsset == nil,
              case let .presented(currentAsset, .raster(presentation)) = state,
              currentAsset.id == asset.id
        else {
            return RasterPlaybackSession(autoplay: autoplay)
        }
        return presentation.playbackSession
    }

    func schedulePlayback(
        asset: ImageAsset,
        presentation: RasterPresentation,
        frame: RasterDecode
    ) {
        presentation.playbackSession.schedule(
            asset: asset,
            decode: frame,
            maxPixelSize: renderMaxPixelSize,
            pipeline: pipeline
        ) { [weak self] nextFrameIndex in
            self?.selectFrame(nextFrameIndex, pausesAnimation: false)
        }
    }

    func resetFrames() {
        if case let .presented(_, .raster(presentation)) = state {
            presentation.playbackSession.pauseForTransition()
        }
        documentPagePrefetch.cancel()
        frameTargetIndex = 0
        pageTargetIndex = 0
        loadedMaxPixelSize = 0
        inFlightImageRequest = nil
        failedImageRequest = nil
        completedImageDemand = nil
        renderMaxPixelSize = viewportMaxPixelSize
        prefetchedAssetID = nil
    }
}
