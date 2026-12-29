import Foundation
import OneView

extension ViewerModel {
    func updateRenderViewport(size: CGSize, backingScale: CGFloat) {
        let budget = ImageRenderPolicy.decodeBudget(viewport: size, backingScale: backingScale)
        viewportMaxPixelSize = budget
        requestRender(maxPixelSize: max(renderMaxPixelSize, budget))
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
        // The pending candidate consumes the latest viewport demand on commit.
        // A refinement must never cancel an explicit reopen of the same URL.
        guard pendingAsset == nil else { return }
        if var handoff = presentationHandoff {
            handoff.refinementDemand = max(handoff.refinementDemand ?? 0, demand)
            publishPresentationHandoff(handoff)
            return
        }
        guard case let .presented(committedAsset, .raster) = state,
              let asset = selectedAsset,
              committedAsset.presentationSessionID == asset.presentationSessionID,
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
        if completedImageDemand?.covers(
            assetID: asset.id,
            frameIndex: targetFrameIndex,
            maxPixelSize: demand
        ) == true {
            return
        }
        loadSelected(presentation: .refinement)
    }

    private var currentImagePresentationID: MediaPresentationID? {
        guard pendingAsset == nil,
              case let .presented(asset, .raster(presentation)) = state,
              selectedAsset?.presentationSessionID == asset.presentationSessionID,
              selectedAsset?.id == asset.id,
              visibleFrameIndex(in: presentation) == rasterTargetFrameIndex
        else { return nil }
        return MediaPresentationID(asset: asset, raster: presentation)
    }

    func loadImageRefinement(
        _ asset: ImageAsset,
        epoch: UInt64
    ) {
        guard case let .presented(_, .raster(presentation)) = state else { return }
        let fingerprint = presentation.decode.sourceFingerprint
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
                    pipeline: pipeline,
                    sourceFingerprint: fingerprint
                )
                guard !Task.isCancelled,
                      isCurrent(asset: asset, epoch: epoch),
                      rasterTargetFrameIndex == targetFrameIndex
                else { return }
                acceptDecoded(decoded, asset: asset, epoch: epoch, requestedMaxPixelSize: requestedMaxPixelSize)
            } catch PresentationPreparationError.sourceChangedDuringPreparation {
                self?.reopenChangedRaster(asset: asset, epoch: epoch)
            } catch is CancellationError {
                // Cancellation is not evidence that this tier cannot be decoded.
                return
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

    func reopenChangedRaster(asset: ImageAsset, epoch: UInt64) {
        guard !Task.isCancelled, isCurrent(asset: asset, epoch: epoch),
              pendingAsset == nil, selectedAsset?.presentationSessionID == asset.presentationSessionID
        else { return }
        pageMemory.forget(asset.id)
        resetFrames()
        loadSelected(presentation: .changedRaster)
    }

    func acceptDecoded(
        _ decoded: RasterDecode,
        asset: ImageAsset,
        epoch: UInt64,
        requestedMaxPixelSize: Int
    ) {
        guard isCurrent(asset: asset, epoch: epoch), pendingAsset == nil,
              case let .presented(currentAsset, .raster(current)) = state,
              currentAsset.id == asset.id,
              currentAsset.presentationSessionID == asset.presentationSessionID,
              decoded.frameIndex == rasterTargetFrameIndex
        else { return }
        guard current.decode.sourceFingerprint == decoded.sourceFingerprint,
              current.container.temporalModel == decoded.container.temporalModel
        else {
            reopenChangedRaster(asset: asset, epoch: epoch)
            return
        }
        let visibleDecoded = decodedWithStableInferredGeometry(decoded, asset: asset)
        failedImageRequest = nil
        completedImageDemand = CompletedImageDemand(
            assetID: asset.id, decoded: visibleDecoded, requestedMaxPixelSize: requestedMaxPixelSize
        )
        let playbackSession = current.playbackSession
        if visibleDecoded.isAnimated {
            playbackSession.accept(visibleDecoded.frame)
        }
        let rasterPresentation = RasterPresentation(
            decode: visibleDecoded,
            playbackSession: playbackSession
        )
        if !visibleDecoded.isAnimated {
            commit(.presented(
                asset,
                .raster(rasterPresentation)
            ), for: asset, epoch: epoch)
        }
        documentPagePrefetch.prefetchNeighbors(of: asset, visibleFrame: visibleDecoded)
        if playbackSession.isPlaying {
            schedulePlayback(
                asset: asset,
                presentation: rasterPresentation,
                frame: visibleDecoded
            )
        }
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
