import Foundation
import OneView

extension ViewerModel {
    func updateRenderViewport(size: CGSize, backingScale: CGFloat) {
        let budget = ImageRenderPolicy.decodeBudget(viewport: size, backingScale: backingScale)
        viewportMaxPixelSize = budget
        requestRender(maxPixelSize: max(renderMaxPixelSize, budget))
        neighborPrefetch.prefetch(catalog: catalog, selectedIndex: selectedIndex, maxPixelSize: budget)
    }

    func requestRender(maxPixelSize: Int) {
        requestSelectedFrameRender(maxPixelSize: maxPixelSize)
    }

    func requestRender(maxPixelSize: Int, for presentationID: MediaPresentationID) {
        guard currentImagePresentationID == presentationID else { return }
        requestSelectedFrameRender(maxPixelSize: maxPixelSize)
    }

    private func requestSelectedFrameRender(maxPixelSize: Int) {
        let demand = max(maxPixelSize, 1)
        renderMaxPixelSize = demand
        if var handoff = presentationHandoff {
            handoff.refinementDemand = max(handoff.refinementDemand ?? 0, demand)
            publishPresentationHandoff(handoff)
            return
        }
        guard case let .presented(committedAsset, .raster(presentation)) = state,
              let asset = selectedAsset,
              committedAsset.id == asset.id
        else { return }
        let targetFrameIndex = rasterTargetFrameIndex
        if let failedImageRequest, failedImageRequest.matches(
            assetID: asset.id,
            frameIndex: targetFrameIndex
        ) {
            guard failedImageRequest.maxPixelSize != demand else { return }
            self.failedImageRequest = nil
        }
        let request = inFlightImageRequest
        let requestMatchesFrame = request?.assetID == asset.id
            && request?.frameIndex == targetFrameIndex
        let requestMaxPixelSize = request?.maxPixelSize ?? 0
        if requestMatchesFrame, requestMaxPixelSize >= demand {
            return
        }
        guard demand > loadedMaxPixelSize else { return }
        if completedImageDemand?.covers(
            assetID: asset.id,
            frameIndex: targetFrameIndex,
            maxPixelSize: demand
        ) == true {
            return
        }
        presentation.playbackSession.cancelScheduledFrame()
        loadSelected(presentation: .refinement)
    }

    private var currentImagePresentationID: MediaPresentationID? {
        guard case let .presented(asset, .raster(presentation)) = state,
              selectedAsset?.id == asset.id,
              visibleFrameIndex(in: presentation) == rasterTargetFrameIndex
        else { return nil }
        return MediaPresentationID(asset: asset, raster: presentation)
    }

    func loadImageRefinement(
        _ asset: ImageAsset,
        epoch: UInt64
    ) {
        let targetFrameIndex = rasterTargetFrameIndex
        let requestedMaxPixelSize = renderMaxPixelSize
        let requestID = UUID()
        let request = ImageRequest(
            id: requestID, assetID: asset.id,
            frameIndex: targetFrameIndex, maxPixelSize: requestedMaxPixelSize
        )
        inFlightImageRequest = request
        loadingTask = Task { [weak self, pipeline] in
            defer { self?.clearImageRequest(id: requestID) }
            do {
                guard let self else { return }
                await presentationRetirement.wait()
                guard isCurrent(asset: asset, epoch: epoch), !Task.isCancelled else {
                    return
                }
                let decoded = try await RasterPresentationLoad.decode(
                    asset,
                    frameIndex: targetFrameIndex,
                    maxPixelSize: requestedMaxPixelSize,
                    intent: .refinement,
                    pipeline: pipeline
                )
                guard !Task.isCancelled,
                      isCurrent(asset: asset, epoch: epoch),
                      rasterTargetFrameIndex == targetFrameIndex
                else { return }
                if acceptDecoded(decoded, asset: asset, epoch: epoch) {
                    completedImageDemand = CompletedImageDemand(request)
                }
            } catch {
                guard let self, !Task.isCancelled, isCurrent(asset: asset, epoch: epoch) else {
                    return
                }
                if recoverFromFailedImageLoad(asset: asset, request: request) {
                    finishPendingLoad(of: asset)
                } else {
                    finishFailedReplacement(
                        of: asset,
                        message: error.localizedDescription,
                        epoch: epoch
                    )
                }
            }
        }
    }

    @discardableResult
    func acceptDecoded(
        _ decoded: RasterDecode,
        asset: ImageAsset,
        epoch: UInt64
    ) -> Bool {
        guard isCurrent(asset: asset, epoch: epoch),
              decoded.frameIndex == rasterTargetFrameIndex
        else { return false }
        let visibleDecoded = decodedWithStableInferredGeometry(decoded, asset: asset)
        failedImageRequest = nil
        loadedMaxPixelSize = max(loadedMaxPixelSize, visibleDecoded.effectiveMaxPixelSize)
        let isFrameTick = visibleDecoded.isAnimated
            && committedAnimationAsset == asset.id
            && pendingAsset == nil
        let playbackSession = rasterPlaybackSession(
            for: asset,
            autoplay: visibleDecoded.isAnimated && preferences.autoplayAnimations
        )
        if visibleDecoded.isAnimated {
            playbackSession.accept(visibleDecoded.frame)
        }
        let rasterPresentation = RasterPresentation(
            decode: visibleDecoded,
            playbackSession: playbackSession
        )
        if !isFrameTick {
            commit(.presented(
                asset,
                .raster(rasterPresentation)
            ), for: asset, epoch: epoch)
        }
        documentPagePrefetch.prefetchNeighbors(
            of: asset,
            visibleFrame: visibleDecoded,
            maxPixelSize: viewportMaxPixelSize
        )
        if playbackSession.isPlaying {
            schedulePlayback(
                asset: asset,
                presentation: rasterPresentation,
                frame: visibleDecoded
            )
        }
        if prefetchedAssetID != asset.id {
            prefetchedAssetID = asset.id
            neighborPrefetch.prefetch(
                catalog: catalog, selectedIndex: selectedIndex, maxPixelSize: viewportMaxPixelSize
            )
        }
        return true
    }

    private var committedAnimationAsset: URL? {
        guard case let .presented(asset, .raster(presentation)) = state,
              presentation.container.isAnimated
        else { return nil }
        return asset.id
    }

    private func clearImageRequest(id: UUID) {
        guard inFlightImageRequest?.id == id else { return }
        inFlightImageRequest = nil
    }

    func recoverFromFailedImageLoad(asset: ImageAsset, request: ImageRequest) -> Bool {
        guard selectedAsset?.id == asset.id,
              case let .presented(visibleAsset, .raster(presentation)) = state,
              visibleAsset.id == asset.id
        else { return false }
        let decoded = visibleDecode(in: presentation)
        failedImageRequest = request
        if decoded.frameIndex != rasterTargetFrameIndex {
            if presentation.container.isAnimated {
                presentation.playbackSession.setPlaying(false)
                presentation.playbackSession.retarget(decoded.frameIndex)
            } else {
                frameTargetIndex = decoded.frameIndex
                pageTargetIndex = decoded.frameIndex
            }
        } else if isAnimationPlaying {
            schedulePlayback(
                asset: visibleAsset,
                presentation: presentation,
                frame: decoded
            )
        }
        return true
    }

    private func decodedWithStableInferredGeometry(_ decoded: RasterDecode, asset: ImageAsset) -> RasterDecode {
        guard decoded.sourceGeometry.isInferred,
              case let .presented(currentAsset, .raster(currentPresentation)) = state,
              currentAsset.id == asset.id,
              currentPresentation.frame.index == decoded.frameIndex,
              currentPresentation.container.sourceGeometry.isInferred
        else { return decoded }
        return decoded.replacingSourceGeometry(currentPresentation.container.sourceGeometry)
    }
}
