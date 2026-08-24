import Foundation
import Observation
import OneView

@MainActor
final class ViewerModel: ObservableObject {
    typealias DocumentOpened = @MainActor ([URL]) -> Void

    @Published private(set) var state: State = .empty
    @Published private(set) var pendingAsset: ImageAsset?
    @Published private(set) var pendingCandidate: PresentationCandidate?
    @Published private(set) var replacementFailure: ReplacementFailure?
    @Published private(set) var catalog: [ImageAsset] = []
    @Published var selectedIndex: Int?
    @Published var pageTargetIndex = 0
    @Published var showsChrome = true
    @Published private(set) var browsingSessionID = UUID()

    let preferences: OneViewPreferences

    var isAnimationPlaying: Bool {
        guard case let .presented(_, .raster(presentation)) = state,
              presentation.container.isAnimated
        else { return false }
        return presentation.playbackSession.isPlaying
    }

    var coldPendingAsset: ImageAsset? {
        guard case .empty = state else { return nil }
        return pendingAsset
    }

    let documentPagePreviews: DocumentPagePreviewProvider
    let pipeline: RasterPipeline
    let presentationResolver: PresentationResolver
    let sourceRepository: PresentationSourceRepository
    let candidateFactory: PresentationCandidateFactory
    private let catalogDiscovery: any FolderCatalogDiscovering
    private let documentOpened: DocumentOpened
    let neighborPrefetch: NeighborPrefetchController
    let documentPagePrefetch: DocumentPagePrefetchController
    private enum CatalogScope {
        case folder
        case explicitSelection
    }

    private var catalogScope = CatalogScope.folder
    var loadingTask: Task<Void, Never>?
    var operationEpoch: UInt64 = 0
    var presentationHandoff: PresentationHandoff?
    let presentationRetirement = PresentationRetirementBarrier()
    var presentationMountReceiptsRequired = false
    private var catalogTask: Task<Void, Never>?
    let textDocumentTransitions = TextDocumentTransitionGate()
    var viewportMaxPixelSize = ImageRenderPolicy.prefetchMaxPixelSize
    var renderMaxPixelSize = ImageRenderPolicy.prefetchMaxPixelSize
    var loadedMaxPixelSize = 0
    var inFlightImageRequest: ImageRequest?
    var failedImageRequest: ImageRequest?
    var completedImageDemand: CompletedImageDemand?
    var prefetchedAssetID: URL?
    let pageMemory = SessionPageMemory()
    let textDocumentViewportMemory = TextDocumentViewportMemory()
    var frameTargetIndex = 0
    private var observedBehavior: ViewerBehaviorSnapshot

    init(
        pipeline: RasterPipeline = RasterPipeline(),
        presentationResolver: PresentationResolver = PresentationResolver(),
        catalogDiscovery: any FolderCatalogDiscovering = FolderCatalogDiscovery(),
        preferences: OneViewPreferences = OneViewPreferences(),
        sourceRepository: PresentationSourceRepository = .shared,
        candidateFactory: PresentationCandidateFactory? = nil,
        documentOpened: @escaping DocumentOpened = { _ in }
    ) {
        self.pipeline = pipeline
        self.presentationResolver = presentationResolver
        self.sourceRepository = sourceRepository
        self.candidateFactory = candidateFactory ?? PresentationCandidateFactory(
            resolver: presentationResolver,
            sourceRepository: sourceRepository,
            rasterPipeline: pipeline
        )
        self.preferences = preferences
        observedBehavior = preferences.snapshot
        documentPagePreviews = DocumentPagePreviewProvider(pipeline: pipeline)
        self.catalogDiscovery = catalogDiscovery
        self.documentOpened = documentOpened
        neighborPrefetch = NeighborPrefetchController(
            pipeline: pipeline,
            presentationResolver: presentationResolver,
            sourceRepository: sourceRepository
        )
        documentPagePrefetch = DocumentPagePrefetchController(pipeline: pipeline)
        observePreferences()
    }

    func publishState(_ state: State) {
        self.state = state
    }

    func publishPendingAsset(_ asset: ImageAsset?) {
        pendingAsset = asset
    }

    func publishPendingCandidate(_ candidate: PresentationCandidate?) {
        pendingCandidate = candidate
    }

    func publishReplacementFailure(_ failure: ReplacementFailure?) {
        replacementFailure = failure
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
        case let .presented(current, presentation) where current.id == previous.id:
            switch presentation {
            case let .svg(svg):
                svg.move(to: movedAsset.url)
            case let .pdf(pdf):
                pdf.move(to: movedAsset.url)
            case let .text(textPresentation):
                textPresentation.document?.acceptRenamedURL(movedAsset.url)
            case let .systemPreview(systemPreview):
                systemPreview.move(to: movedAsset.url)
            case let .video(video):
                video.move(to: movedAsset.url)
            case .raster:
                break
            }
            state = .presented(movedAsset, presentation)
        case let .failed(current, message) where current.id == previous.id:
            state = .failed(movedAsset, message)
        default:
            open(movedAsset.url)
        }
        return true
    }

    private var committedAssetURL: URL? {
        switch state {
        case let .presented(asset, _):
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
        guard let selectedIndex, let selectedAsset else { return }
        rememberCurrentPage()
        catalog[selectedIndex] = ImageAsset(url: selectedAsset.url)
        activateSelection(at: selectedIndex, presentation: .reload)
    }

    private func beginBrowsingSession() {
        browsingSessionID = UUID()
    }

    @discardableResult
    func acceptRemovedFile(_ asset: ImageAsset) -> Bool {
        guard canManageFile(asset), let removedIndex = selectedIndex else { return false }
        currentTextPresentation?.beginEditTransition()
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
        if case let .presented(_, .video(playback)) = state {
            playback.togglePlayback()
            return
        }
        if case let .presented(_, .svg(presentation)) = state {
            presentation.togglePlayback()
            return
        }
        guard case let .presented(asset, .raster(presentation)) = state,
              presentation.container.isAnimated
        else { return }
        if presentation.playbackSession.isPlaying {
            pauseRasterPlayback(presentation)
            return
        }
        presentation.playbackSession.setPlaying(true)
        guard presentation.playbackSession.isPlaying else { return }
        let frame = presentation.playbackSession.visibleFrame ?? presentation.frame
        schedulePlayback(
            asset: asset,
            presentation: presentation,
            frame: RasterDecode(container: presentation.container, frame: frame)
        )
    }

    func suspendPlayback() {
        if case let .presented(_, .video(playback)) = state {
            playback.pause()
        }
        if case let .presented(_, .svg(presentation)) = state {
            presentation.pause()
        }
        guard case let .presented(_, .raster(presentation)) = state,
              presentation.container.isAnimated
        else { return }
        pauseRasterPlayback(presentation)
    }
}

extension ViewerModel {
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
                  self.selectedAsset?.presentationSessionID == selectedAsset.presentationSessionID,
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
