extension ViewerModel {
    func schedulePlayback(asset: ImageAsset, frame: RasterDecode) {
        framePlayback.schedule(
            asset: asset,
            decode: frame,
            maxPixelSize: renderMaxPixelSize,
            pipeline: pipeline
        ) { [weak self] nextFrameIndex in
            self?.selectFrame(nextFrameIndex, pausesAnimation: false)
        }
    }

    func resetFrames() {
        framePlayback.cancel()
        documentPagePrefetch.cancel()
        frameTargetIndex = 0
        pageTargetIndex = 0
        animation.reset(isPlaying: preferences.autoplayAnimations)
        loadedMaxPixelSize = 0
        inFlightImageRequest = nil
        failedImageRequest = nil
        renderMaxPixelSize = viewportMaxPixelSize
        prefetchedAssetID = nil
    }
}
