import Foundation

@MainActor
final class ViewerModel: ObservableObject {
    typealias TextDocumentLoading = @Sendable (URL) async throws -> (TextDocumentFormat, String)

    @Published private(set) var state: State = .empty
    @Published private(set) var pendingAsset: ImageAsset?
    @Published private(set) var catalog: [ImageAsset] = []
    @Published private(set) var selectedIndex: Int?
    @Published private(set) var isAnimationPlaying = true
    @Published private(set) var showsChrome = true

    let documentPagePreviews: DocumentPagePreviewProvider
    private let pipeline: ImagePipeline
    private let catalogDiscovery: any FolderCatalogDiscovering
    private let textDocumentLoader: TextDocumentLoading
    private let neighborPrefetch: NeighborPrefetchController
    private let documentPagePrefetch: DocumentPagePrefetchController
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
    private(set) var frameTargetIndex = 0

    init(
        pipeline: ImagePipeline = ImagePipeline(),
        catalogDiscovery: any FolderCatalogDiscovering = FolderCatalogDiscovery(),
        textDocumentLoader: @escaping TextDocumentLoading = { try await TextDocumentLoader.load($0) }
    ) {
        self.pipeline = pipeline
        documentPagePreviews = DocumentPagePreviewProvider(pipeline: pipeline)
        self.catalogDiscovery = catalogDiscovery
        self.textDocumentLoader = textDocumentLoader
        neighborPrefetch = NeighborPrefetchController(pipeline: pipeline)
        documentPagePrefetch = DocumentPagePrefetchController(pipeline: pipeline)
    }

    private var currentAsset: ImageAsset? {
        guard let selectedIndex, catalog.indices.contains(selectedIndex) else { return nil }
        return catalog[selectedIndex]
    }

    var navigableFrameCount: Int {
        guard case let .ready(asset, decoded) = state,
              currentAsset?.id == asset.id
        else { return 1 }
        return decoded.frameCount
    }

    func open(_ url: URL) {
        guard url.isFileURL else { return }
        let normalizedURL = url.standardizedFileURL
        transitionAfterSavingCurrentDocument { [weak self] in
            self?.openImmediately(normalizedURL)
        }
    }

    private func openImmediately(_ normalizedURL: URL) {
        let selectedAsset = ImageAsset(url: normalizedURL)
        catalog = [selectedAsset]
        selectedIndex = 0
        resetFrames()
        loadSelected(presentation: .navigation)
        discoverCatalog(containing: normalizedURL, selectedAsset: selectedAsset)
    }

    func showPrevious() {
        guard let selectedIndex, selectedIndex > 0 else { return }
        selectAssetAfterSaving(at: selectedIndex - 1)
    }

    func showNext() {
        guard let selectedIndex, selectedIndex + 1 < catalog.count else { return }
        selectAssetAfterSaving(at: selectedIndex + 1)
    }

    func showPreviousFrame() {
        guard canShowPreviousFrame else { return }
        selectFrame(frameTargetIndex - 1, pausesAnimation: true)
    }

    func showNextFrame() {
        guard canShowNextFrame else { return }
        selectFrame(frameTargetIndex + 1, pausesAnimation: true)
    }

    func showFrame(at index: Int) {
        selectFrame(index, pausesAnimation: true)
    }

    func togglePlayback() {
        if case let .video(_, playback) = state {
            playback.togglePlayback()
            return
        }
        guard isAnimated else { return }
        isAnimationPlaying.toggle()
        if isAnimationPlaying, case let .ready(asset, decoded) = state {
            schedulePlayback(asset: asset, frame: decoded)
        } else {
            framePlayback.cancel()
        }
    }

    func suspendPlayback() {
        if case let .video(_, playback) = state {
            playback.pause()
        }
        guard isAnimated else { return }
        isAnimationPlaying = false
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
        guard let presentationID = currentImagePresentationID else { return }
        requestRender(maxPixelSize: maxPixelSize, for: presentationID)
    }

    func requestRender(maxPixelSize: Int, for presentationID: MediaPresentationID) {
        guard currentImagePresentationID == presentationID else { return }
        let demand = min(max(maxPixelSize, 1), ImageRenderPolicy.maximumDecodePixelSize)
        renderMaxPixelSize = demand
        guard case let .ready(asset, _) = state else {
            return
        }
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
              currentAsset?.id == asset.id,
              decoded.frameIndex == frameTargetIndex
        else { return nil }
        return MediaPresentationID(asset: asset, decoded: decoded)
    }

    private func loadSelected(presentation: LoadPresentation) {
        loadingTask?.cancel()
        inFlightImageRequest = nil
        guard let asset = currentAsset else {
            pendingAsset = nil
            if case let .video(_, playback) = state { playback.invalidate() }
            state = .empty
            return
        }
        if presentation == .navigation { pendingAsset = asset }
        switch MediaFormatPolicy.kind(for: asset.url) {
        case .video:
            loadVideo(asset)
        case .text:
            loadTextDocument(asset)
        default:
            loadImage(asset, presentation: presentation)
        }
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
                let preview =
                    presentation != .refinement
                        ? await pipeline.cachedPreview(asset, frameIndex: targetFrameIndex)
                        : nil
                if let preview {
                    guard !Task.isCancelled else { return }
                    self?.acceptDecoded(
                        preview, asset: asset, maxPixelSize: ImageRenderPolicy.prefetchMaxPixelSize
                    )
                    if requestedMaxPixelSize <= ImageRenderPolicy.prefetchMaxPixelSize {
                        return
                    }
                }

                let decoded = try await pipeline.decode(
                    asset, frameIndex: targetFrameIndex, maxPixelSize: requestedMaxPixelSize
                )
                guard let self, !Task.isCancelled,
                      currentAsset?.id == asset.id,
                      frameTargetIndex == targetFrameIndex
                else { return }
                acceptDecoded(decoded, asset: asset, maxPixelSize: requestedMaxPixelSize)
            } catch {
                guard let self, !Task.isCancelled, currentAsset?.id == asset.id else { return }
                if !recoverFromFailedImageLoad(asset: asset, request: request) {
                    commit(.failed(asset, error.localizedDescription), for: asset)
                } else {
                    finishPendingLoad(of: asset)
                }
            }
        }
    }

    private func loadVideo(_ asset: ImageAsset) {
        loadingTask = Task { [weak self] in
            do {
                let playback = try await VideoPlaybackController.load(asset.url)
                guard let self, !Task.isCancelled, currentAsset?.id == asset.id else {
                    playback.invalidate()
                    return
                }
                commit(.video(asset, playback), for: asset)
            } catch {
                guard let self, !Task.isCancelled, currentAsset?.id == asset.id else { return }
                commit(.failed(asset, error.localizedDescription), for: asset)
            }
        }
    }

    private func loadTextDocument(_ asset: ImageAsset) {
        loadingTask = Task { [weak self, textDocumentLoader] in
            do {
                let (format, source) = try await textDocumentLoader(asset.url)
                guard let self, !Task.isCancelled, currentAsset?.id == asset.id else { return }
                commit(.text(
                    asset,
                    EditableTextDocument(url: asset.url, format: format, source: source)
                ), for: asset)
            } catch {
                guard let self, !Task.isCancelled, currentAsset?.id == asset.id else { return }
                commit(.failed(asset, error.localizedDescription), for: asset)
            }
        }
    }

    private func acceptDecoded(_ decoded: DecodedImage, asset: ImageAsset, maxPixelSize: Int) {
        guard currentAsset?.id == asset.id,
              decoded.frameIndex == frameTargetIndex
        else { return }
        let visibleDecoded = decodedWithStableInferredGeometry(decoded, asset: asset)
        failedImageRequest = nil
        loadedMaxPixelSize = max(loadedMaxPixelSize, maxPixelSize)
        commit(.ready(asset, visibleDecoded), for: asset)
        documentPagePrefetch.prefetchNeighbors(of: asset, visibleFrame: visibleDecoded)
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

    private func clearImageRequest(id: UUID) {
        guard inFlightImageRequest?.id == id else { return }
        inFlightImageRequest = nil
    }

    private func recoverFromFailedImageLoad(asset: ImageAsset, request: ImageRequest) -> Bool {
        guard currentAsset?.id == asset.id,
              case let .ready(visibleAsset, decoded) = state,
              visibleAsset.id == asset.id
        else { return false }
        failedImageRequest = request
        if decoded.frameIndex != frameTargetIndex {
            frameTargetIndex = decoded.frameIndex
            if isAnimated {
                isAnimationPlaying = false
                framePlayback.cancel()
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
        guard currentAsset?.id == asset.id else { return }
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

    private func selectFrame(_ index: Int, pausesAnimation: Bool) {
        guard index >= 0, index < navigableFrameCount else { return }
        documentPagePrefetch.cancel()
        if pausesAnimation, isAnimated {
            isAnimationPlaying = false
            framePlayback.cancel()
        } else if isAnimated {
            framePlayback.beginAutomaticFrameTransition()
        }
        frameTargetIndex = index
        loadedMaxPixelSize = 0
        failedImageRequest = nil
        loadSelected(presentation: isAnimated ? .refinement : .navigation)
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

    private func resetFrames() {
        framePlayback.cancel()
        documentPagePrefetch.cancel()
        frameTargetIndex = 0
        isAnimationPlaying = true
        loadedMaxPixelSize = 0
        inFlightImageRequest = nil
        failedImageRequest = nil
        renderMaxPixelSize = viewportMaxPixelSize
        prefetchedAssetID = nil
    }

    private func discoverCatalog(containing selectedURL: URL, selectedAsset: ImageAsset) {
        catalogTask?.cancel()
        catalogTask = Task { [weak self, catalogDiscovery] in
            guard let discovered = try? await catalogDiscovery.discover(containing: selectedURL) else { return }
            guard let self, !Task.isCancelled, currentAsset?.url == selectedURL else { return }

            var assets = discovered.assets
            if let index = assets.firstIndex(where: { $0.url == selectedURL }) {
                assets[index] = selectedAsset
                catalog = assets
                selectedIndex = index
                neighborPrefetch.prefetch(catalog: assets, selectedIndex: index, maxPixelSize: viewportMaxPixelSize)
            }
        }
    }
}

extension ViewerModel {
    func toggleChrome() {
        showsChrome.toggle()
    }

    private func selectAssetAfterSaving(at index: Int) {
        guard catalog.indices.contains(index) else { return }
        let targetID = catalog[index].id
        transitionAfterSavingCurrentDocument { [weak self] in
            guard let self,
                  let targetIndex = catalog.firstIndex(where: { $0.id == targetID })
            else { return }
            selectedIndex = targetIndex
            resetFrames()
            loadSelected(presentation: .navigation)
        }
    }
}
