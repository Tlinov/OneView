import OneView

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
