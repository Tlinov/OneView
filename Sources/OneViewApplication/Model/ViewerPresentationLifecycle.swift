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
            presentationHandoff = handoff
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

    func loadSelected(presentation: LoadPresentation) {
        let epoch = beginPresentationOperation()
        guard let asset = selectedAsset else {
            clearCommittedPresentation()
            return
        }
        if presentation != .refinement { publishPendingAsset(asset) }
        guard presentation != .refinement else {
            loadImageRefinement(
                asset,
                epoch: epoch
            )
            return
        }

        loadingTask = Task { [weak self] in
            guard let self else { return }
            await presentationRetirement.wait()
            guard isCurrent(asset: asset, epoch: epoch), !Task.isCancelled else {
                return
            }
            await loadInitialCandidate(
                asset,
                presentation: presentation,
                epoch: epoch
            )
        }
    }

    private func beginPresentationOperation() -> UInt64 {
        cancelUnconsumedPresentationHandoff()
        loadingTask?.cancel()
        if let pendingCandidate { presentationRetirement.retire(pendingCandidate) }
        publishPendingCandidate(nil)
        publishReplacementFailure(nil)
        inFlightImageRequest = nil
        operationEpoch &+= 1
        return operationEpoch
    }

    private func clearCommittedPresentation() {
        publishPendingAsset(nil)
        publishReplacementFailure(nil)
        let previous = state
        publishState(.empty)
        if case let .presented(_, presentation) = previous { presentation.invalidate() }
    }

    private func loadInitialCandidate(
        _ asset: ImageAsset,
        presentation intent: LoadPresentation,
        epoch: UInt64
    ) async {
        let requestedItemIndex = rasterTargetFrameIndex
        let requestedMaxPixelSize = renderMaxPixelSize
        var candidate: PresentationCandidate?
        do {
            let built = try await candidateFactory.makeCandidate(
                for: asset,
                options: candidateOptions(
                    for: asset,
                    intent: intent,
                    itemIndex: requestedItemIndex,
                    maxPixelSize: requestedMaxPixelSize
                )
            )
            candidate = built
            guard isCurrent(asset: asset, epoch: epoch), !Task.isCancelled else {
                await presentationRetirement.retire(built).value
                return
            }

            publishPendingCandidate(built)
            await Task.yield()
            try await built.prepare()
            guard isCurrent(asset: asset, epoch: epoch),
                  pendingCandidate === built,
                  !Task.isCancelled
            else {
                await discardCandidate(built)
                return
            }

            let prepared = try await built.commit()
            acceptInitialPresentation(
                prepared,
                asset: asset,
                epoch: epoch,
                requestedItemIndex: requestedItemIndex,
                requestedMaxPixelSize: requestedMaxPixelSize
            )
        } catch is CancellationError {
            if let candidate { await discardCandidate(candidate) }
        } catch {
            if let candidate { await discardCandidate(candidate) }
            guard !Task.isCancelled, isCurrent(asset: asset, epoch: epoch) else { return }
            if requestedItemIndex > 0 {
                pageMemory.forget(asset.id)
                frameTargetIndex = 0
                pageTargetIndex = 0
                loadSelected(presentation: .navigation)
            } else {
                finishFailedReplacement(
                    of: asset,
                    message: error.localizedDescription,
                    epoch: epoch
                )
            }
        }
    }

    private func candidateOptions(
        for asset: ImageAsset,
        intent: LoadPresentation,
        itemIndex: Int,
        maxPixelSize: Int
    ) -> PresentationCandidateOptions {
        var options = PresentationCandidateOptions()
        options.itemIndex = itemIndex
        options.rasterMaxPixelSize = maxPixelSize
        options.rasterLoad = intent == .reload ? .reload : .navigation
        options.rasterAllowsProgressivePreview = intent == .navigation
        options.rasterSourceGeometryOverride = stableRasterGeometry(
            for: asset,
            frameIndex: itemIndex
        )
        options.autoplayAnimations = preferences.autoplayAnimations
        options.autoplayVideos = preferences.autoplayVideos
        options.svgScriptPolicy = preferences.svgScriptPolicy
        options.textPresentation = currentTextPresentation
        options.textViewportMemory = textDocumentViewportMemory
        options.sessionFailure = { [weak self] presentation, error in
            self?.handleSessionFailure(presentation, error: error)
        }
        return options
    }

    private func discardCandidate(_ candidate: PresentationCandidate) async {
        if pendingCandidate === candidate { publishPendingCandidate(nil) }
        await presentationRetirement.retire(candidate).value
    }

    private func stableRasterGeometry(
        for asset: ImageAsset,
        frameIndex: Int
    ) -> ImageSourceGeometry? {
        guard case let .presented(currentAsset, .raster(presentation)) = state,
              currentAsset.id == asset.id,
              presentation.frame.index == frameIndex,
              presentation.container.sourceGeometry.isInferred
        else { return nil }
        return presentation.container.sourceGeometry
    }

    private func handleSessionFailure(
        _ presentation: PreparedPresentation,
        error: Error
    ) {
        guard case let .presented(asset, current) = state,
              current.sharesLifecycleOwner(with: presentation)
        else { return }
        commit(
            .failed(asset, error.localizedDescription),
            for: asset,
            epoch: operationEpoch
        )
    }

    private func acceptInitialPresentation(
        _ presentation: PreparedPresentation,
        asset: ImageAsset,
        epoch: UInt64,
        requestedItemIndex: Int,
        requestedMaxPixelSize: Int
    ) {
        guard isCurrent(asset: asset, epoch: epoch) else {
            presentation.invalidate()
            return
        }

        switch presentation {
        case let .raster(raster):
            let decoded = raster.decode
            guard decoded.frameIndex == requestedItemIndex else {
                presentation.invalidate()
                finishFailedReplacement(
                    of: asset,
                    message: PresentationPreparationError.renderingFailed.localizedDescription,
                    epoch: epoch
                )
                return
            }
            failedImageRequest = nil
            loadedMaxPixelSize = max(loadedMaxPixelSize, decoded.effectiveMaxPixelSize)
            completedImageDemand = CompletedImageDemand(
                assetID: asset.id,
                frameIndex: decoded.frameIndex,
                maxPixelSize: decoded.effectiveMaxPixelSize
            )
            let refinementDemand = decoded.effectiveMaxPixelSize < requestedMaxPixelSize
                ? requestedMaxPixelSize
                : nil
            commit(
                .presented(asset, presentation),
                for: asset,
                epoch: epoch,
                refinementDemand: refinementDemand
            )
            documentPagePrefetch.prefetchNeighbors(
                of: asset,
                visibleFrame: decoded,
                maxPixelSize: viewportMaxPixelSize
            )
            if raster.playbackSession.isPlaying {
                schedulePlayback(asset: asset, presentation: raster, frame: decoded)
            }
            prefetchNeighborsIfNeeded(for: asset)
        case let .pdf(controller):
            frameTargetIndex = controller.pageIndex
            pageTargetIndex = controller.pageIndex
            commit(.presented(asset, presentation), for: asset, epoch: epoch)
        case .svg, .video, .text, .systemPreview:
            commit(.presented(asset, presentation), for: asset, epoch: epoch)
        }
    }

    private func prefetchNeighborsIfNeeded(for asset: ImageAsset) {
        guard prefetchedAssetID != asset.id else { return }
        prefetchedAssetID = asset.id
        neighborPrefetch.prefetch(
            catalog: catalog,
            selectedIndex: selectedIndex,
            maxPixelSize: viewportMaxPixelSize
        )
    }

    private func loadImageRefinement(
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
    private func acceptDecoded(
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

    private func recoverFromFailedImageLoad(asset: ImageAsset, request: ImageRequest) -> Bool {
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

    func finishPendingLoad(of asset: ImageAsset) {
        guard pendingAsset?.id == asset.id else { return }
        publishPendingAsset(nil)
    }

    private func finishFailedReplacement(
        of asset: ImageAsset,
        message: String,
        epoch: UInt64
    ) {
        guard isCurrent(asset: asset, epoch: epoch) else { return }
        currentTextPresentation?.endEditTransition(allowsEditing: true)
        if case .presented = state {
            publishPendingCandidate(nil)
            publishReplacementFailure(ReplacementFailure(asset: asset, message: message))
            finishPendingLoad(of: asset)
        } else {
            publishReplacementFailure(nil)
            commit(.failed(asset, message), for: asset, epoch: epoch)
        }
    }

    func isCurrent(asset: ImageAsset, epoch: UInt64) -> Bool {
        selectedAsset?.id == asset.id && operationEpoch == epoch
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
                presentation.playbackSession.setPlaying(false)
            } else {
                presentation.playbackSession.beginAutomaticFrameTransition()
            }
            advanceAnimationFrame(to: index)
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
    private func advanceAnimationFrame(to index: Int) {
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
                      presentation.playbackSession.targetFrameIndex == index
                else { return }
                if acceptDecoded(decoded, asset: asset, epoch: epoch) {
                    completedImageDemand = CompletedImageDemand(
                        assetID: asset.id,
                        frameIndex: index,
                        maxPixelSize: demand
                    )
                }
            } catch {
                guard let self, !Task.isCancelled, selectedAsset?.id == asset.id else { return }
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
