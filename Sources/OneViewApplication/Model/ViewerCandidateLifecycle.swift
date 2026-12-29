import Foundation
import OneView

extension ViewerModel {
    func loadSelected(presentation: LoadPresentation, svgOpening: SVGOpeningRequest? = nil) {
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
                svgOpening: svgOpening,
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

    func clearCommittedPresentation() {
        publishPendingAsset(nil)
        publishReplacementFailure(nil)
        let previous = state
        publishState(.empty)
        if case let .presented(_, presentation) = previous { presentation.invalidate() }
    }

    private func loadInitialCandidate(
        _ asset: ImageAsset,
        presentation intent: LoadPresentation,
        svgOpening: SVGOpeningRequest?,
        epoch: UInt64
    ) async {
        let requestedItemIndex = rasterTargetFrameIndex
        let requestedMaxPixelSize = renderMaxPixelSize
        var candidate: PresentationCandidate?
        do {
            let entry = await FileEntryIdentity.capture(asset.url)
            try Task.checkCancellation()
            var options = candidateOptions(
                for: asset, intent: intent, itemIndex: requestedItemIndex, maxPixelSize: requestedMaxPixelSize
            )
            options.svgOpening = svgOpening
            let built = try await candidateFactory.makeCandidate(for: asset, options: options)
            candidate = built
            guard isCurrent(asset: asset, epoch: epoch), !Task.isCancelled else {
                await presentationRetirement.retire(built).value
                return
            }

            publishPendingCandidate(built)
            // The window binding stages synchronously. prepare() owns the
            // cancellable task and already suspends this operation.
            try await built.prepare()
            guard isCurrent(asset: asset, epoch: epoch),
                  pendingCandidate === built,
                  !Task.isCancelled
            else {
                await discardCandidate(built)
                return
            }

            let prepared = try await built.commit()
            if isCurrent(asset: asset, epoch: epoch) {
                rememberAcceptedEntry(entry, for: asset)
            }
            acceptInitialPresentation(
                prepared,
                asset: asset,
                epoch: epoch,
                requestedItemIndex: requestedItemIndex,
                requestedMaxPixelSize: requestedMaxPixelSize
            )
        } catch is CancellationError {
            if let candidate { await discardCandidate(candidate) }
            if isCurrent(asset: asset, epoch: epoch), !Task.isCancelled { cancelOpening() }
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
        options.requestPDFPassword = { [weak self] retry in
            guard let self else { throw CancellationError() }
            return try await pdfPasswordPrompt.request(for: asset.url, retry: retry)
        }
        options.itemIndex = itemIndex
        options.rasterMaxPixelSize = maxPixelSize
        options.rasterLoad = intent == .reload ? .reload : .navigation
        options.rasterAllowsProgressivePreview = intent == .navigation
        if intent != .reload, intent != .changedRaster {
            options.rasterSourceGeometryOverride = stableRasterGeometry(for: asset, frameIndex: itemIndex)
        }
        options.autoplayAnimations = intent != .changedRaster && preferences.autoplayAnimations
        options.autoplayVideos = preferences.autoplayVideos
        options.svgScriptPolicy = preferences.svgScriptPolicy
        options.textPresentation = currentTextPresentation
        options.draftStore = draftStore
        options.textViewMode = preferences.textViewMode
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
        if case let .text(controller) = current, let document = controller.document, document.saveState != .saved {
            retainInterruptedDocument(document, window: controller.inputState.window)
        }
        if let handoff = presentationHandoff {
            if case .presented = handoff.previousState, strandedDocument == nil {
                cancelOpening()
                publishReplacementFailure(ReplacementFailure(asset: asset, message: error.localizedDescription))
            } else {
                cancelUnconsumedPresentationHandoff()
                if case let .presented(_, previous) = handoff.previousState { previous.invalidate() }
                openingOrigin = nil
                publishState(.failed(asset, error.localizedDescription))
            }
            return
        }
        if pendingAsset != nil { cancelOpening() }
        // A failed navigation can leave B selected while the mounted A dies.
        // A terminal failure belongs to the mounted session, regardless of intent.
        guard case let .presented(_, stillCurrent) = state,
              stillCurrent.sharesLifecycleOwner(with: current) else { return }
        publishReplacementFailure(nil)
        publishState(.failed(asset, error.localizedDescription))
        current.invalidate()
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
            let completed = CompletedImageDemand(assetID: asset.id, decoded: decoded)
            completedImageDemand = completed
            let currentDemand = max(requestedMaxPixelSize, renderMaxPixelSize)
            let covered = completed.covers(
                assetID: asset.id,
                frameIndex: requestedItemIndex,
                maxPixelSize: currentDemand
            )
            commit(
                .presented(asset, presentation),
                for: asset,
                epoch: epoch,
                refinementDemand: covered ? nil : currentDemand
            )
            documentPagePrefetch.prefetchNeighbors(of: asset, visibleFrame: decoded)
            if raster.playbackSession.isPlaying {
                schedulePlayback(asset: asset, presentation: raster, frame: decoded)
            }
        case .pdf, .svg, .video, .text, .systemPreview:
            commit(.presented(asset, presentation), for: asset, epoch: epoch)
        }
        prefetchNeighbors(for: asset)
    }

    func prefetchNeighbors(for _: ImageAsset) {
        neighborPrefetch.prefetch(catalog: catalog, selectedIndex: selectedIndex)
    }

    func finishPendingLoad(of asset: ImageAsset) {
        guard pendingAsset?.presentationSessionID == asset.presentationSessionID else { return }
        publishPendingAsset(nil)
    }

    func finishFailedReplacement(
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
        selectedAsset?.presentationSessionID == asset.presentationSessionID
            && selectedAsset?.url == asset.url && operationEpoch == epoch
    }
}
