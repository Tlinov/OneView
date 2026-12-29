import AppKit
import Combine
import Foundation
import Observation
import OneView

@MainActor
final class ViewerModel: ObservableObject {
    typealias DocumentOpened = @MainActor ([URL]) -> Void

    @Published private(set) var state: State = .empty

    /// Window bindings observe preparation independently. The visible document must
    /// not lay itself out again while its successor is still being read.
    @MainActor
    final class PendingLoad: ObservableObject {
        let cancelled = PassthroughSubject<Void, Never>()
        @Published fileprivate(set) var asset: ImageAsset?
        @Published fileprivate(set) var candidate: PresentationCandidate?
    }

    let pending = PendingLoad()
    var pendingAsset: ImageAsset? {
        pending.asset
    }

    var pendingCandidate: PresentationCandidate? {
        pending.candidate
    }

    @Published private(set) var replacementFailure: ReplacementFailure?
    @Published private(set) var catalog: [ImageAsset] = [] {
        didSet { positionLookup = nil }
    }

    var acceptedEntries: [UUID: FileEntryIdentity] = [:]
    struct CatalogPosition {
        let id: UUID
        let url: URL
        let index: Int?
    }

    var positionLookup: CatalogPosition?
    // Selection may already point at B while the file context still owns A.
    private(set) var selectedIndex: Int?
    @Published var pageTargetIndex = 0
    @Published var chromeState = ViewerChromeState()
    var pendingNavigationHeaderHint = false
    var navigationHeaderHintTask: Task<Void, Never>?
    var chromeHoverDidSuppress: (@MainActor () -> Void)?
    @Published private var openingStatusAsset: ImageAsset?
    var showsOpeningStatus: Bool {
        openingStatusAsset != nil
    }

    private var openingStatusTask: Task<Void, Never>?
    struct OpeningOrigin {
        var catalog: [ImageAsset]
        let selectedIndex: Int?
        let browsingSessionID: UUID
        let catalogScope: CatalogScope
        let rasterFrameIndex: Int?
    }

    var openingOrigin: OpeningOrigin?
    @Published private(set) var browsingSessionID = UUID()

    let readingHistory = TextReadingHistory()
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
    let catalogDiscovery: any FolderCatalogDiscovering
    let documentOpened: DocumentOpened
    var openFilesHandler: (@MainActor ([URL]) -> Void)?
    let neighborPrefetch: NeighborPrefetchController
    let documentPagePrefetch: DocumentPagePrefetchController
    enum CatalogScope {
        case folder
        case explicitSelection
    }

    var catalogScope = CatalogScope.folder
    var loadingTask: Task<Void, Never>?
    var operationEpoch: UInt64 = 0
    @Published private(set) var presentationHandoff: PresentationHandoff?
    let presentationRetirement = PresentationRetirementBarrier()
    var presentationMountReceiptsRequired = false
    private var catalogTask: Task<Void, Never>?
    let textDocumentTransitions = TextDocumentTransitionGate()
    var draftStore: OneViewDraftStore?
    @Published var strandedDocument: EditableTextDocument?
    weak var recoveryWindow: NSWindow?
    var pendingTextMode: (id: UUID, mode: TextDocumentViewMode)?
    var viewportMaxPixelSize = ImageRenderPolicy.prefetchMaxPixelSize
    var renderMaxPixelSize = ImageRenderPolicy.prefetchMaxPixelSize
    var inFlightImageRequest: ImageRequest?
    var failedImageRequest: ImageRequest?
    var completedImageDemand: CompletedImageDemand?
    let pdfPasswordPrompt = PDFPasswordPrompt()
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
            sourceRepository: sourceRepository,
            svgAdmitted: { [weak candidateFactory = self.candidateFactory, weak preferences] in
                guard let preferences else { return }
                await candidateFactory?.anticipateSVG(scriptPolicy: preferences.svgScriptPolicy)
            }
        )
        documentPagePrefetch = DocumentPagePrefetchController(pipeline: pipeline)
        observePreferences()
    }

    func publishState(_ state: State) {
        if currentTextPresentation != nil { pendingTextMode = nil }
        self.state = state
        if case let .presented(asset, presentation) = state {
            bindReadingNavigation(to: asset, presentation: presentation)
        }
    }

    func publishPendingAsset(_ asset: ImageAsset?) {
        openingStatusTask?.cancel()
        // Pending-asset observers can synchronously mount and fit the successor.
        // Its final chrome geometry must already exclude the completed status.
        let isColdOpening = if case .empty = state { true } else { false }
        let visible = isColdOpening ? asset : nil
        if openingStatusAsset != visible {
            openingStatusAsset = visible
        }
        pending.asset = asset
        guard let asset, !showsOpeningStatus else { return }
        openingStatusTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            guard let self, pendingAsset?.presentationSessionID == asset.presentationSessionID else { return }
            openingStatusAsset = asset
        }
    }

    func restoreOpeningOrigin() {
        guard let origin = openingOrigin else { return }
        catalog = origin.catalog
        selectedIndex = origin.selectedIndex
        browsingSessionID = origin.browsingSessionID
        catalogScope = origin.catalogScope
        if let index = origin.rasterFrameIndex {
            frameTargetIndex = index
            pageTargetIndex = index
        }
        openingOrigin = nil
        refreshFolderCatalog()
    }

    func publishPendingCandidate(_ candidate: PresentationCandidate?) {
        guard pending.candidate !== candidate else { return }
        pending.candidate = candidate
    }

    func publishReplacementFailure(_ failure: ReplacementFailure?) {
        guard replacementFailure != nil || failure != nil else { return }
        replacementFailure = failure
        if let failure, readingHistory.pending?.destination.url == failure.asset.url.standardizedFileURL {
            readingHistory.pending = nil
        }
    }

    func publishSelectedIndex(_ index: Int?) {
        selectedIndex = index
    }

    func publishPresentationHandoff(_ handoff: PresentationHandoff?) {
        presentationHandoff = handoff
    }

    func publishCatalog(_ catalog: [ImageAsset]) {
        self.catalog = catalog
    }

    func cancelCatalogDiscovery() {
        catalogTask?.cancel()
        catalogTask = nil
    }

    func open(_ url: URL) {
        open(url, svgOpening: nil)
    }

    func open(_ url: URL, svgOpening: SVGOpeningRequest?) {
        guard url.isFileURL else { return }
        let normalizedURL = url.standardizedFileURL
        transitionAfterSavingCurrentDocument { [weak self] in
            guard let self else { return }
            documentOpened([normalizedURL])
            if normalizedURL == committedAssetURL, selectedAsset?.url == normalizedURL {
                reloadSelected()
            } else {
                openImmediately(normalizedURL, svgOpening: svgOpening)
            }
        }
    }

    /// Несколько выбранных файлов образуют собственный каталог листания —
    /// вместо молчаливого открытия только первого из выделения.
    func open(_ urls: [URL], svgOpening: SVGOpeningRequest? = nil) {
        let files = urls.filter(\.isFileURL)
        guard files.count > 1 else {
            if let first = files.first { open(first, svgOpening: svgOpening) }
            return
        }
        let assets = files.map { ImageAsset(url: $0) }
        transitionAfterSavingCurrentDocument { [weak self] in
            guard let self else { return }
            documentOpened(assets.map(\.url))
            rememberOpeningOrigin()
            rememberCurrentPage()
            catalogTask?.cancel()
            beginBrowsingSession()
            catalogScope = .explicitSelection
            catalog = assets
            activateSelection(at: 0, svgOpening: svgOpening)
        }
    }

    var committedAssetURL: URL? {
        switch state {
        case let .presented(asset, _):
            asset.url
        case .empty, .failed:
            nil
        }
    }

    func openImmediately(_ normalizedURL: URL, svgOpening: SVGOpeningRequest? = nil) {
        rememberOpeningOrigin()
        rememberCurrentPage()
        beginBrowsingSession()
        catalogScope = .folder
        let selectedAsset = ImageAsset(url: normalizedURL)
        catalog = [selectedAsset]
        activateSelection(at: 0, svgOpening: svgOpening)
        discoverCatalog(containing: normalizedURL, selectedAsset: selectedAsset)
    }

    private func reloadSelected() {
        guard let selectedIndex, let selectedAsset else { return }
        rememberOpeningOrigin()
        rememberCurrentPage()
        catalog[selectedIndex] = ImageAsset(url: selectedAsset.url)
        activateSelection(at: selectedIndex, presentation: .reload)
    }

    private func beginBrowsingSession() {
        browsingSessionID = UUID()
        pendingNavigationHeaderHint = false
        dismissNavigationHeaderHint()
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
        if case let .presented(_, .pdf(pdf)) = state { pdf.saveReadingPosition() }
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
        let behavior = preferences.snapshot
        catalogTask = Task(priority: .utility) { [weak self, catalogDiscovery] in
            guard let discovered = try? await catalogDiscovery.discover(
                containing: selectedURL,
                behavior: behavior
            ) else { return }
            guard let self, !Task.isCancelled,
                  self.selectedAsset?.url == selectedURL,
                  self.selectedAsset?.presentationSessionID == selectedAsset.presentationSessionID,
                  preferences.folderNavigationMode == behavior.folderNavigationMode
            else { return }

            var assets = discovered.assets
            if let index = assets.firstIndex(where: { $0.url == selectedURL }) {
                assets[index] = selectedAsset
                catalog = assets
                selectedIndex = index
                prefetchNeighbors(for: selectedAsset)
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
