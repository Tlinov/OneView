import Foundation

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
        guard case .presented(_, .raster) = state,
              let asset = selectedAsset,
              MediaFormatPolicy.kind(for: asset.url) == .image
        else { return }
        if let failedImageRequest, failedImageRequest.matches(assetID: asset.id, frameIndex: frameTargetIndex) {
            guard failedImageRequest.maxPixelSize != demand else { return }
            self.failedImageRequest = nil
        }
        let request = inFlightImageRequest
        let requestMatchesFrame = request?.assetID == asset.id
            && request?.frameIndex == frameTargetIndex
        let requestMaxPixelSize = request?.maxPixelSize ?? 0
        if requestMatchesFrame, requestMaxPixelSize >= demand {
            return
        }
        guard demand > loadedMaxPixelSize else { return }
        framePlayback.cancel()
        loadSelected(presentation: .refinement)
    }

    private var currentImagePresentationID: MediaPresentationID? {
        guard case let .presented(asset, .raster(presentation)) = state,
              selectedAsset?.id == asset.id,
              presentation.frame.index == frameTargetIndex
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
            loadImage(asset, presentation: presentation, epoch: epoch)
            return
        }

        loadingTask = Task { [weak self] in
            await self?.resolveAndLoad(asset, presentation: presentation, epoch: epoch)
        }
    }

    private func beginPresentationOperation() -> UInt64 {
        loadingTask?.cancel()
        if let pendingPresentation {
            pendingPresentation.invalidate()
            publishPendingPresentation(nil)
        }
        inFlightImageRequest = nil
        operationEpoch &+= 1
        return operationEpoch
    }

    private func clearCommittedPresentation() {
        publishPendingAsset(nil)
        if case let .presented(_, presentation) = state {
            presentation.invalidate()
        }
        publishState(.empty)
    }

    private func resolveAndLoad(
        _ asset: ImageAsset,
        presentation: LoadPresentation,
        epoch: UInt64
    ) async {
        do {
            let plan = try await presentationResolver.resolve(asset.url)
            guard isCurrent(asset: asset, epoch: epoch) else { return }
            switch plan {
            case .raster:
                loadImage(asset, presentation: presentation, epoch: epoch)
            case .pdf:
                loadPDF(asset, epoch: epoch)
            case .svg:
                loadSVG(asset, epoch: epoch)
            case .video:
                loadVideo(asset, epoch: epoch)
            case let .text(format):
                loadTextDocument(asset, format: format, epoch: epoch)
            case .systemPreview:
                loadSystemPreview(asset, epoch: epoch)
            }
        } catch {
            guard !Task.isCancelled, isCurrent(asset: asset, epoch: epoch) else { return }
            commit(.failed(asset, error.localizedDescription), for: asset, epoch: epoch)
        }
    }

    /// Полностью удовлетворяющий кэш коммитится один раз; prefetch-tier
    /// показывается мгновенным первым кадром перед полным декодом.
    private func presentCachedFrame(
        _ asset: ImageAsset,
        frameIndex: Int,
        demand: Int,
        epoch: UInt64
    ) async -> Bool {
        if let satisfied = await pipeline.cachedDecoded(
            asset, frameIndex: frameIndex, satisfying: demand
        ) {
            guard !Task.isCancelled, isCurrent(asset: asset, epoch: epoch) else { return true }
            acceptDecoded(satisfied, asset: asset, maxPixelSize: demand, epoch: epoch)
            return true
        }
        if let preview = await pipeline.cachedPreview(asset, frameIndex: frameIndex) {
            guard !Task.isCancelled, isCurrent(asset: asset, epoch: epoch) else { return true }
            acceptDecoded(
                preview, asset: asset,
                maxPixelSize: ImageRenderPolicy.prefetchMaxPixelSize,
                epoch: epoch
            )
        }
        return false
    }

    private func loadImage(
        _ asset: ImageAsset,
        presentation: LoadPresentation,
        epoch: UInt64
    ) {
        let targetFrameIndex = frameTargetIndex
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
                if presentation == .navigation {
                    let satisfied = await self?.presentCachedFrame(
                        asset,
                        frameIndex: targetFrameIndex,
                        demand: requestedMaxPixelSize,
                        epoch: epoch
                    ) == true
                    if satisfied { return }
                }

                let decoded = if presentation == .reload {
                    try await pipeline.reload(
                        asset,
                        frameIndex: targetFrameIndex,
                        maxPixelSize: requestedMaxPixelSize
                    )
                } else {
                    try await pipeline.decode(
                        asset,
                        frameIndex: targetFrameIndex,
                        maxPixelSize: requestedMaxPixelSize
                    )
                }
                guard let self, !Task.isCancelled,
                      isCurrent(asset: asset, epoch: epoch),
                      frameTargetIndex == targetFrameIndex
                else { return }
                acceptDecoded(
                    decoded,
                    asset: asset,
                    maxPixelSize: requestedMaxPixelSize,
                    epoch: epoch
                )
            } catch {
                guard let self, !Task.isCancelled, isCurrent(asset: asset, epoch: epoch) else {
                    return
                }
                if recoverFromFailedImageLoad(asset: asset, request: request) {
                    finishPendingLoad(of: asset)
                } else if presentation != .refinement, targetFrameIndex > 0 {
                    // Запомненная страница исчезла из файла — честный фолбэк к первой.
                    pageMemory.forget(asset.id)
                    frameTargetIndex = 0
                    pageTargetIndex = 0
                    loadSelected(presentation: .navigation)
                } else {
                    commit(.failed(asset, error.localizedDescription), for: asset, epoch: epoch)
                }
            }
        }
    }

    private func loadSVG(_ asset: ImageAsset, epoch: UInt64) {
        let shouldAutoplay = preferences.autoplayAnimations
        loadingTask = Task { [weak self, sourceRepository] in
            do {
                let document = try await sourceRepository.takeSVG(asset.url)
                try Task.checkCancellation()
                let presentation = SVGPresentationController(
                    document: document,
                    autoplay: shouldAutoplay
                )
                guard let self, isCurrent(asset: asset, epoch: epoch) else {
                    presentation.invalidate()
                    return
                }
                publishPendingPresentation(.svg(presentation))
                await Task.yield()
                do {
                    try await presentation.prepare()
                } catch {
                    presentation.invalidate()
                    throw error
                }
                guard !Task.isCancelled, isCurrent(asset: asset, epoch: epoch) else {
                    presentation.invalidate()
                    return
                }
                commit(.presented(asset, .svg(presentation)), for: asset, epoch: epoch)
            } catch {
                guard let self, !Task.isCancelled, isCurrent(asset: asset, epoch: epoch) else {
                    return
                }
                commit(.failed(asset, error.localizedDescription), for: asset, epoch: epoch)
            }
        }
    }

    private func loadPDF(_ asset: ImageAsset, epoch: UInt64) {
        let requestedPageIndex = frameTargetIndex
        loadingTask = Task { [weak self, sourceRepository] in
            do {
                let source = try await sourceRepository.takePDF(asset.url)
                try Task.checkCancellation()
                let presentation = try PDFPresentationController.load(
                    source,
                    pageIndex: requestedPageIndex
                )
                guard let self, isCurrent(asset: asset, epoch: epoch) else {
                    presentation.invalidate()
                    return
                }
                frameTargetIndex = presentation.pageIndex
                pageTargetIndex = presentation.pageIndex
                publishPendingPresentation(.pdf(presentation))
                await Task.yield()
                do {
                    try await presentation.prepare()
                } catch {
                    presentation.invalidate()
                    throw error
                }
                guard !Task.isCancelled, isCurrent(asset: asset, epoch: epoch) else {
                    presentation.invalidate()
                    return
                }
                commit(.presented(asset, .pdf(presentation)), for: asset, epoch: epoch)
            } catch {
                guard let self, !Task.isCancelled, isCurrent(asset: asset, epoch: epoch) else {
                    return
                }
                if requestedPageIndex > 0 {
                    pageMemory.forget(asset.id)
                    frameTargetIndex = 0
                    pageTargetIndex = 0
                    loadSelected(presentation: .navigation)
                } else {
                    commit(.failed(asset, error.localizedDescription), for: asset, epoch: epoch)
                }
            }
        }
    }

    private func loadVideo(_ asset: ImageAsset, epoch: UInt64) {
        let shouldAutoplay = preferences.autoplayVideos
        loadingTask = Task { [weak self, sourceRepository] in
            do {
                let source = try await sourceRepository.takeVideo(asset.url)
                try Task.checkCancellation()
                let playback = VideoPlaybackController.load(source)
                guard let self, !Task.isCancelled, isCurrent(asset: asset, epoch: epoch) else {
                    playback.invalidate()
                    return
                }
                if shouldAutoplay {
                    playback.play()
                }
                commit(.presented(asset, .video(playback)), for: asset, epoch: epoch)
            } catch {
                guard let self, !Task.isCancelled, isCurrent(asset: asset, epoch: epoch) else {
                    return
                }
                commit(.failed(asset, error.localizedDescription), for: asset, epoch: epoch)
            }
        }
    }

    private func loadSystemPreview(_ asset: ImageAsset, epoch: UInt64) {
        let shouldAutoplay = preferences.autoplayVideos
        loadingTask = Task { [weak self, sourceRepository] in
            let source = try? await sourceRepository.takeSystemPreview(asset.url)
            guard !Task.isCancelled else { return }
            let presentation = SystemPreviewController(
                url: asset.url,
                autoplay: shouldAutoplay,
                sourceGeometry: source?.sourceGeometry
                    ?? .inferredPoints(CGSize(width: 900, height: 600))
            )
            guard let self, isCurrent(asset: asset, epoch: epoch) else {
                presentation.invalidate()
                return
            }
            publishPendingPresentation(.systemPreview(presentation))
            await Task.yield()
            do {
                try await presentation.prepare()
                guard !Task.isCancelled, isCurrent(asset: asset, epoch: epoch) else {
                    presentation.invalidate()
                    return
                }
                commit(
                    .presented(asset, .systemPreview(presentation)),
                    for: asset,
                    epoch: epoch
                )
            } catch {
                presentation.invalidate()
                guard !Task.isCancelled, isCurrent(asset: asset, epoch: epoch) else { return }
                commit(.failed(asset, error.localizedDescription), for: asset, epoch: epoch)
            }
        }
    }

    private func loadTextDocument(
        _ asset: ImageAsset,
        format: TextDocumentFormat,
        epoch: UInt64
    ) {
        loadingTask = Task { [weak self, sourceRepository] in
            do {
                let loaded = try await sourceRepository.takeText(
                    asset.url,
                    format: format
                )
                guard let self, !Task.isCancelled, isCurrent(asset: asset, epoch: epoch) else {
                    return
                }
                commit(.presented(
                    asset,
                    .text(EditableTextDocument(
                        url: asset.url,
                        format: loaded.format,
                        source: loaded.source,
                        fileSnapshot: loaded.fileSnapshot
                    ))
                ), for: asset, epoch: epoch)
            } catch {
                guard let self, !Task.isCancelled, isCurrent(asset: asset, epoch: epoch) else {
                    return
                }
                commit(.failed(asset, error.localizedDescription), for: asset, epoch: epoch)
            }
        }
    }

    private func acceptDecoded(
        _ decoded: RasterDecode,
        asset: ImageAsset,
        maxPixelSize: Int,
        epoch: UInt64
    ) {
        guard isCurrent(asset: asset, epoch: epoch),
              decoded.frameIndex == frameTargetIndex
        else { return }
        let visibleDecoded = decodedWithStableInferredGeometry(decoded, asset: asset)
        failedImageRequest = nil
        loadedMaxPixelSize = max(loadedMaxPixelSize, maxPixelSize)
        let isFrameTick = visibleDecoded.isAnimated && committedAnimationAsset == asset.id
        if visibleDecoded.isAnimated {
            animation.accept(frame: visibleDecoded.frame)
        }
        if !isFrameTick {
            commit(.presented(
                asset,
                .raster(RasterPresentation(decode: visibleDecoded, playback: animation))
            ), for: asset, epoch: epoch)
        }
        documentPagePrefetch.prefetchNeighbors(
            of: asset,
            visibleFrame: visibleDecoded,
            maxPixelSize: viewportMaxPixelSize
        )
        if isAnimationPlaying {
            schedulePlayback(asset: asset, frame: visibleDecoded)
        }
        if prefetchedAssetID != asset.id {
            prefetchedAssetID = asset.id
            neighborPrefetch.prefetch(
                catalog: catalog, selectedIndex: selectedIndex, maxPixelSize: viewportMaxPixelSize
            )
        }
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
        let decoded = presentation.decode
        failedImageRequest = request
        if decoded.frameIndex != frameTargetIndex {
            frameTargetIndex = decoded.frameIndex
            if isAnimated {
                animation.setPlaying(false)
                animation.retarget(decoded.frameIndex)
                framePlayback.cancel()
            } else {
                pageTargetIndex = decoded.frameIndex
            }
        } else if isAnimationPlaying {
            schedulePlayback(asset: visibleAsset, frame: decoded)
        }
        return true
    }

    private func finishPendingLoad(of asset: ImageAsset) {
        guard pendingAsset?.id == asset.id else { return }
        publishPendingAsset(nil)
    }

    private func commit(_ nextState: State, for asset: ImageAsset, epoch: UInt64) {
        let signposter = PresentationInstrumentation.signposter
        let interval = signposter.beginInterval(
            "CommitPresentation",
            id: signposter.makeSignpostID()
        )
        defer { signposter.endInterval("CommitPresentation", interval) }

        guard isCurrent(asset: asset, epoch: epoch) else { return }
        if let pendingPresentation {
            let becomesCommitted: Bool = if case let .presented(_, nextPresentation) = nextState {
                pendingPresentation.isIdentical(to: nextPresentation)
            } else {
                false
            }
            if !becomesCommitted {
                pendingPresentation.invalidate()
            }
            publishPendingPresentation(nil)
        }
        if case let .presented(_, currentPresentation) = state {
            let retainsCurrentPresentation: Bool = if case let .presented(_, nextPresentation) = nextState {
                currentPresentation.isIdentical(to: nextPresentation)
            } else {
                false
            }
            if !retainsCurrentPresentation {
                currentPresentation.invalidate()
            }
        }
        publishState(nextState)
        finishPendingLoad(of: asset)
    }

    private func isCurrent(asset: ImageAsset, epoch: UInt64) -> Bool {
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
        if isAnimated {
            if pausesAnimation {
                animation.setPlaying(false)
                framePlayback.cancel()
            } else {
                framePlayback.beginAutomaticFrameTransition()
            }
            advanceAnimationFrame(to: index)
            return
        }
        frameTargetIndex = index
        pageTargetIndex = index
        loadedMaxPixelSize = 0
        failedImageRequest = nil
        loadSelected(presentation: .navigation)
    }

    /// Короткий путь кадра анимации: без конвейера навигации, ревизий и заявок —
    /// кадр обычно уже в кэше, и его нужно только показать и запланировать следующий.
    private func advanceAnimationFrame(to index: Int) {
        guard case let .presented(asset, .raster) = state else { return }
        let epoch = operationEpoch
        frameTargetIndex = index
        animation.retarget(index)
        let demand = renderMaxPixelSize
        loadingTask?.cancel()
        loadingTask = Task { [weak self, pipeline] in
            do {
                let decoded = try await pipeline.decode(
                    asset, frameIndex: index, maxPixelSize: demand
                )
                guard let self, !Task.isCancelled,
                      selectedAsset?.id == asset.id,
                      frameTargetIndex == index
                else { return }
                acceptDecoded(decoded, asset: asset, maxPixelSize: demand, epoch: epoch)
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
