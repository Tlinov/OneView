import Foundation
import OneView

extension ViewerModel {
    var currentAnimatedRasterPresentation: RasterPresentation? {
        guard pendingAsset == nil,
              case let .presented(asset, .raster(presentation)) = state,
              selectedAsset?.id == asset.id,
              selectedAsset?.presentationSessionID == asset.presentationSessionID,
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
        guard presentation.container.isAnimated, let frame = presentation.playbackSession.visibleFrame else {
            return presentation.decode
        }
        return RasterDecode(
            container: presentation.container, frame: frame,
            sourceIdentity: presentation.decode.sourceIdentity
        )
    }

    func movedRaster(_ presentation: RasterPresentation, to asset: ImageAsset) -> RasterPresentation {
        let owner = presentation.playbackSession
        guard let decoded = presentation.decode.rebindingSource(afterMoveTo: asset.url) else {
            owner.setPlaying(false)
            owner.retarget(visibleFrameIndex(in: presentation))
            return presentation
        }
        return RasterPresentation(decode: decoded, playbackSession: owner)
    }

    /// An outstanding decode still belongs to the old URL. Resume an interrupted
    /// transition against the moved file, leaving a running frame timer intact.
    func resumeMovedRasterIfNeeded(_ asset: ImageAsset) {
        guard pendingAsset == nil,
              selectedAsset?.presentationSessionID == asset.presentationSessionID,
              case let .presented(_, .raster(presentation)) = state else { return }
        let changingFrame = presentation.container.isAnimated
            && presentation.playbackSession.targetFrameIndex != visibleFrameIndex(in: presentation)
        guard changingFrame || inFlightImageRequest != nil else { return }
        loadSelected(presentation: .refinement)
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
        ) { [weak self, weak owner = presentation.playbackSession] nextFrameIndex in
            guard let owner, self?.currentAnimatedRasterPresentation?.playbackSession === owner else { return }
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
        if pageTargetIndex != 0 { pageTargetIndex = 0 }
        inFlightImageRequest = nil
        failedImageRequest = nil
        completedImageDemand = nil
        renderMaxPixelSize = viewportMaxPixelSize
    }

    func selectFrame(_ index: Int, pausesAnimation: Bool) {
        guard index >= 0, index < navigableFrameCount else { return }
        if case let .presented(_, .pdf(presentation)) = state {
            guard presentation.selectPage(at: index) else { return }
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
        if let asset = selectedAsset { documentPagePrefetch.select(index, in: asset) }
        frameTargetIndex = index
        pageTargetIndex = index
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
                    asset, frameIndex: index, maxPixelSize: demand,
                    matchingSourceFingerprint: presentation.decode.sourceFingerprint
                )
                guard let self, !Task.isCancelled,
                      selectedAsset?.id == asset.id,
                      currentAnimatedRasterPresentation?.playbackSession === presentation.playbackSession,
                      presentation.playbackSession.targetFrameIndex == index,
                      !requiresPlayback || presentation.playbackSession.isPlaying
                else { return }
                acceptDecoded(decoded, asset: asset, epoch: epoch, requestedMaxPixelSize: demand)
            } catch PresentationPreparationError.sourceChangedDuringPreparation {
                self?.reopenChangedRaster(asset: asset, epoch: epoch)
            } catch {
                guard let self, !Task.isCancelled, selectedAsset?.id == asset.id,
                      currentAnimatedRasterPresentation?.playbackSession === presentation.playbackSession,
                      !requiresPlayback || presentation.playbackSession.isPlaying
                else { return }
                if error is CancellationError {
                    pauseRasterPlayback(presentation)
                    return
                }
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
