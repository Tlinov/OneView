import Foundation
import Observation

@MainActor
final class ViewerModel: ObservableObject {
    typealias TextDocumentLoading = @Sendable (URL) async throws -> TextDocumentLoader.LoadedDocument
    typealias DocumentOpened = @MainActor ([URL]) -> Void

    @Published private(set) var state: State = .empty
    @Published private(set) var pendingAsset: ImageAsset?
    @Published private(set) var catalog: [ImageAsset] = []
    @Published var selectedIndex: Int?
    @Published var pageTargetIndex = 0
    @Published var showsChrome = true
    @Published private(set) var browsingSessionID = UUID()

    let animation = AnimationPlayback()
    let preferences: ImagenPreferences

    var isAnimationPlaying: Bool {
        animation.isPlaying
    }

    let documentPagePreviews: DocumentPagePreviewProvider
    private let pipeline: ImagePipeline
    private let catalogDiscovery: any FolderCatalogDiscovering
    private let textDocumentLoader: TextDocumentLoading
    private let documentOpened: DocumentOpened
    let neighborPrefetch: NeighborPrefetchController
    private let documentPagePrefetch: DocumentPagePrefetchController
    private enum CatalogScope {
        case folder
        case explicitSelection
    }

    private var catalogScope = CatalogScope.folder
    private var loadingTask: Task<Void, Never>?
    private var catalogTask: Task<Void, Never>?
    let textDocumentTransitions = TextDocumentTransitionGate()
    private let framePlayback = FramePlaybackController()
    private var viewportMaxPixelSize = ImageRenderPolicy.prefetchMaxPixelSize
    private var renderMaxPixelSize = ImageRenderPolicy.prefetchMaxPixelSize
    private var loadedMaxPixelSize = 0
    private var inFlightImageRequest: ImageRequest?
    private var failedImageRequest: ImageRequest?
    private var prefetchedAssetID: URL?
    let pageMemory = SessionPageMemory()
    let textDocumentViewportMemory = TextDocumentViewportMemory()
    var frameTargetIndex = 0
    private var observedBehavior: ViewerBehaviorSnapshot

    init(
        pipeline: ImagePipeline = ImagePipeline(),
        catalogDiscovery: any FolderCatalogDiscovering = FolderCatalogDiscovery(),
        preferences: ImagenPreferences = ImagenPreferences(),
        textDocumentLoader: @escaping TextDocumentLoading = { try await TextDocumentLoader.loadDocument($0) },
        documentOpened: @escaping DocumentOpened = { _ in }
    ) {
        self.pipeline = pipeline
        self.preferences = preferences
        observedBehavior = preferences.snapshot
        documentPagePreviews = DocumentPagePreviewProvider(pipeline: pipeline)
        self.catalogDiscovery = catalogDiscovery
        self.textDocumentLoader = textDocumentLoader
        self.documentOpened = documentOpened
        neighborPrefetch = NeighborPrefetchController(pipeline: pipeline)
        documentPagePrefetch = DocumentPagePrefetchController(pipeline: pipeline)
        observePreferences()
    }

    func open(_ url: URL) {
        guard url.isFileURL else { return }
        let normalizedURL = url.standardizedFileURL
        transitionAfterSavingCurrentDocument { [weak self] in
            guard let self else { return }
            documentOpened([normalizedURL])
            if normalizedURL == committedAssetURL, selectedAsset?.url == normalizedURL {
                reloadSelected()
            } else {
                openImmediately(normalizedURL)
            }
        }
    }

    /// Несколько выбранных файлов образуют собственный каталог листания —
    /// вместо молчаливого открытия только первого из выделения.
    func open(_ urls: [URL]) {
        let fileURLs = urls.filter(\.isFileURL).map(\.standardizedFileURL)
        guard fileURLs.count > 1 else {
            fileURLs.first.map(open)
            return
        }
        transitionAfterSavingCurrentDocument { [weak self] in
            guard let self else { return }
            documentOpened(fileURLs)
            rememberCurrentPage()
            catalogTask?.cancel()
            beginBrowsingSession()
            catalogScope = .explicitSelection
            catalog = fileURLs.map { ImageAsset(url: $0) }
            activateSelection(at: 0)
        }
    }

    /// Переименование не перезапускает сессию: каталог, выбор и уже показанное
    /// содержимое остаются на месте, меняется только адрес файла.
    func acceptSelectedAssetMoved(to destinationURL: URL) -> Bool {
        guard let selectedIndex, catalog.indices.contains(selectedIndex) else { return false }
        let previous = catalog[selectedIndex]
        let movedAsset = previous.moved(to: destinationURL.standardizedFileURL)
        catalog[selectedIndex] = movedAsset
        pageMemory.rename(from: previous.id, to: movedAsset.id)
        switch state {
        case let .ready(current, decoded) where current.id == previous.id:
            state = .ready(movedAsset, decoded)
        case let .video(current, playback) where current.id == previous.id:
            state = .video(movedAsset, playback)
        case let .text(current, document) where current.id == previous.id:
            document.acceptRenamedURL(movedAsset.url)
            state = .text(movedAsset, document)
        case let .failed(current, message) where current.id == previous.id:
            state = .failed(movedAsset, message)
        default:
            open(movedAsset.url)
        }
        return true
    }

    private var committedAssetURL: URL? {
        switch state {
        case let .ready(asset, _), let .video(asset, _), let .text(asset, _):
            selectedAsset?.id == asset.id ? asset.url : nil
        case .empty, .failed:
            nil
        }
    }

    private func openImmediately(_ normalizedURL: URL) {
        rememberCurrentPage()
        beginBrowsingSession()
        catalogScope = .folder
        let selectedAsset = ImageAsset(url: normalizedURL)
        catalog = [selectedAsset]
        activateSelection(at: 0)
        discoverCatalog(containing: normalizedURL, selectedAsset: selectedAsset)
    }

    private func reloadSelected() {
        guard let selectedIndex, selectedAsset != nil else { return }
        rememberCurrentPage()
        activateSelection(at: selectedIndex, presentation: .reload)
    }

    private func beginBrowsingSession() {
        browsingSessionID = UUID()
    }

    @discardableResult
    func acceptRemovedFile(_ asset: ImageAsset) -> Bool {
        guard canManageFile(asset), let removedIndex = selectedIndex else { return false }
        currentTextDocument?.freezeForTransition()
        rememberCurrentPage()
        catalogTask?.cancel()
        catalog.remove(at: removedIndex)
        pageMemory.forget(asset.id)

        guard !catalog.isEmpty else {
            selectedIndex = nil
            resetFrames()
            loadSelected(presentation: .navigation)
            return true
        }

        activateSelection(at: min(removedIndex, catalog.count - 1))
        return true
    }

    func togglePlayback() {
        if case let .video(_, playback) = state {
            playback.togglePlayback()
            return
        }
        guard isAnimated else { return }
        animation.setPlaying(!animation.isPlaying)
        if animation.isPlaying, case let .ready(asset, decoded) = state {
            schedulePlayback(asset: asset, frame: animation.frame ?? decoded)
        } else {
            framePlayback.cancel()
        }
    }

    func suspendPlayback() {
        if case let .video(_, playback) = state {
            playback.pause()
        }
        guard isAnimated else { return }
        animation.setPlaying(false)
        framePlayback.cancel()
    }
}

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
        guard let asset = selectedAsset,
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
        guard case let .ready(asset, decoded) = state,
              selectedAsset?.id == asset.id,
              decoded.frameIndex == frameTargetIndex
        else { return nil }
        return MediaPresentationID(asset: asset, decoded: decoded)
    }

    func loadSelected(presentation: LoadPresentation) {
        loadingTask?.cancel()
        inFlightImageRequest = nil
        guard let asset = selectedAsset else {
            pendingAsset = nil
            if case let .video(_, playback) = state { playback.invalidate() }
            state = .empty
            return
        }
        if presentation != .refinement { pendingAsset = asset }
        switch MediaFormatPolicy.kind(for: asset.url) {
        case .video:
            loadVideo(asset)
        case .text:
            loadTextDocument(asset)
        default:
            loadImage(asset, presentation: presentation)
        }
    }

    /// Полностью удовлетворяющий кэш коммитится один раз; prefetch-tier
    /// показывается мгновенным первым кадром перед полным декодом.
    private func presentCachedFrame(
        _ asset: ImageAsset,
        frameIndex: Int,
        demand: Int
    ) async -> Bool {
        if let satisfied = await pipeline.cachedDecoded(
            asset, frameIndex: frameIndex, satisfying: demand
        ) {
            guard !Task.isCancelled else { return true }
            acceptDecoded(satisfied, asset: asset, maxPixelSize: demand)
            return true
        }
        if let preview = await pipeline.cachedPreview(asset, frameIndex: frameIndex) {
            guard !Task.isCancelled else { return true }
            acceptDecoded(
                preview, asset: asset,
                maxPixelSize: ImageRenderPolicy.prefetchMaxPixelSize
            )
        }
        return false
    }

    private func loadImage(_ asset: ImageAsset, presentation: LoadPresentation) {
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
                        asset, frameIndex: targetFrameIndex, demand: requestedMaxPixelSize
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
                      selectedAsset?.id == asset.id,
                      frameTargetIndex == targetFrameIndex
                else { return }
                acceptDecoded(decoded, asset: asset, maxPixelSize: requestedMaxPixelSize)
            } catch {
                guard let self, !Task.isCancelled, selectedAsset?.id == asset.id else { return }
                if recoverFromFailedImageLoad(asset: asset, request: request) {
                    finishPendingLoad(of: asset)
                } else if presentation != .refinement, targetFrameIndex > 0 {
                    // Запомненная страница исчезла из файла — честный фолбэк к первой.
                    pageMemory.forget(asset.id)
                    frameTargetIndex = 0
                    pageTargetIndex = 0
                    loadSelected(presentation: .navigation)
                } else {
                    commit(.failed(asset, error.localizedDescription), for: asset)
                }
            }
        }
    }

    private func loadVideo(_ asset: ImageAsset) {
        let shouldAutoplay = preferences.autoplayVideos
        loadingTask = Task { [weak self] in
            do {
                let playback = try await VideoPlaybackController.load(asset.url)
                guard let self, !Task.isCancelled, selectedAsset?.id == asset.id else {
                    playback.invalidate()
                    return
                }
                commit(.video(asset, playback), for: asset)
                if shouldAutoplay {
                    playback.play()
                }
            } catch {
                guard let self, !Task.isCancelled, selectedAsset?.id == asset.id else { return }
                commit(.failed(asset, error.localizedDescription), for: asset)
            }
        }
    }

    private func loadTextDocument(_ asset: ImageAsset) {
        loadingTask = Task { [weak self, textDocumentLoader] in
            do {
                let loaded = try await textDocumentLoader(asset.url)
                guard let self, !Task.isCancelled, selectedAsset?.id == asset.id else { return }
                commit(.text(
                    asset,
                    EditableTextDocument(
                        url: asset.url,
                        format: loaded.format,
                        source: loaded.source,
                        fileSnapshot: loaded.fileSnapshot
                    )
                ), for: asset)
            } catch {
                guard let self, !Task.isCancelled, selectedAsset?.id == asset.id else { return }
                commit(.failed(asset, error.localizedDescription), for: asset)
            }
        }
    }

    private func acceptDecoded(_ decoded: DecodedImage, asset: ImageAsset, maxPixelSize: Int) {
        guard selectedAsset?.id == asset.id,
              decoded.frameIndex == frameTargetIndex
        else { return }
        let visibleDecoded = decodedWithStableInferredGeometry(decoded, asset: asset)
        failedImageRequest = nil
        loadedMaxPixelSize = max(loadedMaxPixelSize, maxPixelSize)
        let isFrameTick = visibleDecoded.isAnimated && committedAnimationAsset == asset.id
        if visibleDecoded.isAnimated {
            animation.accept(frame: visibleDecoded)
        }
        if !isFrameTick {
            commit(.ready(asset, visibleDecoded), for: asset)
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
        guard case let .ready(asset, decoded) = state, decoded.isAnimated else { return nil }
        return asset.id
    }

    private func clearImageRequest(id: UUID) {
        guard inFlightImageRequest?.id == id else { return }
        inFlightImageRequest = nil
    }

    private func recoverFromFailedImageLoad(asset: ImageAsset, request: ImageRequest) -> Bool {
        guard selectedAsset?.id == asset.id,
              case let .ready(visibleAsset, decoded) = state,
              visibleAsset.id == asset.id
        else { return false }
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
        pendingAsset = nil
    }

    private func commit(_ nextState: State, for asset: ImageAsset) {
        guard selectedAsset?.id == asset.id else { return }
        if case let .video(_, playback) = state { playback.invalidate() }
        state = nextState
        finishPendingLoad(of: asset)
    }

    private func decodedWithStableInferredGeometry(_ decoded: DecodedImage, asset: ImageAsset) -> DecodedImage {
        guard decoded.sourceGeometry.isInferred,
              case let .ready(currentAsset, currentDecoded) = state,
              currentAsset.id == asset.id,
              currentDecoded.frameIndex == decoded.frameIndex,
              currentDecoded.sourceGeometry.isInferred
        else { return decoded }
        return decoded.replacingSourceGeometry(currentDecoded.sourceGeometry)
    }

    func selectFrame(_ index: Int, pausesAnimation: Bool) {
        guard index >= 0, index < navigableFrameCount else { return }
        documentPagePrefetch.cancel()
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
        guard case let .ready(asset, _) = state else { return }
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
                acceptDecoded(decoded, asset: asset, maxPixelSize: demand)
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

    private func schedulePlayback(asset: ImageAsset, frame: DecodedImage) {
        framePlayback.schedule(
            asset: asset,
            frame: frame,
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

    private func discoverCatalog(containing selectedURL: URL, selectedAsset: ImageAsset) {
        catalogTask?.cancel()
        catalogTask = Task { [weak self, catalogDiscovery] in
            guard let self else { return }
            let behavior = preferences.snapshot
            guard let discovered = try? await catalogDiscovery.discover(
                containing: selectedURL,
                behavior: behavior
            ) else { return }
            guard !Task.isCancelled,
                  self.selectedAsset?.url == selectedURL,
                  preferences.folderNavigationMode == behavior.folderNavigationMode
            else { return }

            var assets = discovered.assets
            if let index = assets.firstIndex(where: { $0.url == selectedURL }) {
                assets[index] = selectedAsset
                catalog = assets
                selectedIndex = index
                neighborPrefetch.prefetch(catalog: assets, selectedIndex: index, maxPixelSize: viewportMaxPixelSize)
            }
        }
    }

    func refreshFolderCatalog() {
        guard catalogScope == .folder, let selectedAsset else { return }
        discoverCatalog(containing: selectedAsset.url, selectedAsset: selectedAsset)
    }

    private func observePreferences() {
        withObservationTracking {
            _ = preferences.snapshot
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let previous = observedBehavior
                observedBehavior = preferences.snapshot
                observePreferences()
                if previous.folderNavigationMode != observedBehavior.folderNavigationMode {
                    refreshFolderCatalog()
                }
            }
        }
    }
}
