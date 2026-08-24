import Foundation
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

    func pauseRasterPlayback(_ presentation: RasterPresentation) {
        let visibleFrameIndex = visibleFrameIndex(in: presentation)
        let interruptsAutomaticTransition =
            presentation.playbackSession.targetFrameIndex != visibleFrameIndex
        presentation.playbackSession.setPlaying(false)
        guard interruptsAutomaticTransition else { return }
        loadingTask?.cancel()
        presentation.playbackSession.retarget(visibleFrameIndex)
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

    func selectFrame(_ index: Int, pausesAnimation: Bool) {
        guard index >= 0, index < navigableFrameCount else { return }
        documentPagePrefetch.cancel()
        if case let .presented(_, .pdf(presentation)) = state {
            guard presentation.selectPage(at: index) else { return }
            frameTargetIndex = index
            pageTargetIndex = index
            pageMemory.remember(index, for: presentation.url)
            return
        }
        if let presentation = currentAnimatedRasterPresentation {
            if pausesAnimation {
                pauseRasterPlayback(presentation)
            } else {
                guard presentation.playbackSession.isPlaying else { return }
                presentation.playbackSession.beginAutomaticFrameTransition()
            }
            advanceAnimationFrame(to: index, requiresPlayback: !pausesAnimation)
            return
        }
        frameTargetIndex = index
        pageTargetIndex = index
        loadedMaxPixelSize = 0
        failedImageRequest = nil
        completedImageDemand = nil
        loadSelected(presentation: .navigation)
    }

    /// Короткий путь кадра анимации: без конвейера навигации, ревизий и заявок —
    /// кадр обычно уже в кэше, и его нужно только показать и запланировать следующий.
    private func advanceAnimationFrame(to index: Int, requiresPlayback: Bool) {
        guard case let .presented(asset, .raster(presentation)) = state else { return }
        let epoch = operationEpoch
        presentation.playbackSession.retarget(index)
        let demand = renderMaxPixelSize
        loadingTask?.cancel()
        loadingTask = Task { [weak self, pipeline] in
            do {
                let decoded = try await pipeline.decode(
                    asset, frameIndex: index, maxPixelSize: demand
                )
                guard let self, !Task.isCancelled,
                      selectedAsset?.id == asset.id,
                      presentation.playbackSession.targetFrameIndex == index,
                      !requiresPlayback || presentation.playbackSession.isPlaying
                else { return }
                if acceptDecoded(decoded, asset: asset, epoch: epoch) {
                    completedImageDemand = CompletedImageDemand(
                        assetID: asset.id,
                        frameIndex: index,
                        maxPixelSize: demand
                    )
                }
            } catch {
                guard let self, !Task.isCancelled, selectedAsset?.id == asset.id,
                      !requiresPlayback || presentation.playbackSession.isPlaying
                else { return }
                _ = recoverFromFailedImageLoad(
                    asset: asset,
                    request: ImageRequest(
                        id: UUID(), assetID: asset.id,
                        frameIndex: index, maxPixelSize: demand
                    )
                )
            }
        }
    }
}
