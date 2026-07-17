import AppKit
import Foundation

private enum ViewerLoadPresentation {
    case loading
    case navigation
    case refinement
}

@MainActor
final class ViewerModel: ObservableObject {
    enum State {
        case empty
        case loading(ImageAsset)
        case ready(ImageAsset, DecodedImage)
        case video(ImageAsset, VideoPlaybackController)
        case text(ImageAsset, EditableTextDocument)
        case failed(ImageAsset, String)
    }

    @Published private(set) var state: State = .empty
    @Published private(set) var catalog: [ImageAsset] = []
    @Published private(set) var selectedIndex: Int?
    @Published private(set) var frameIndex = 0
    @Published private(set) var frameCount = 1
    @Published private(set) var isAnimated = false
    @Published private(set) var isAnimationPlaying = true
    @Published private(set) var showsChrome = true

    let documentPagePreviews: DocumentPagePreviewProvider
    private let pipeline: ImagePipeline
    private let catalogDiscovery: any FolderCatalogDiscovering
    private let neighborPrefetch: NeighborPrefetchController
    private var loadingTask: Task<Void, Never>?
    private var catalogTask: Task<Void, Never>?
    private let framePlayback = FramePlaybackController()
    private var viewportMaxPixelSize = ImageRenderPolicy.prefetchMaxPixelSize
    private var renderMaxPixelSize = ImageRenderPolicy.prefetchMaxPixelSize
    private var loadedMaxPixelSize = 0
    private var prefetchedAssetID: URL?

    init(
        pipeline: ImagePipeline = ImagePipeline(),
        catalogDiscovery: any FolderCatalogDiscovering = FolderCatalogDiscovery()
    ) {
        self.pipeline = pipeline
        documentPagePreviews = DocumentPagePreviewProvider(pipeline: pipeline)
        self.catalogDiscovery = catalogDiscovery
        neighborPrefetch = NeighborPrefetchController(pipeline: pipeline)
    }

    private var currentAsset: ImageAsset? {
        guard let selectedIndex, catalog.indices.contains(selectedIndex) else { return nil }
        return catalog[selectedIndex]
    }

    func open(_ url: URL) {
        guard url.isFileURL else { return }
        let normalizedURL = url.standardizedFileURL
        let selectedAsset = ImageAsset(url: normalizedURL)
        catalog = [selectedAsset]
        selectedIndex = 0
        resetFrames()
        loadSelected(presentation: .loading)
        discoverCatalog(containing: normalizedURL, selectedAsset: selectedAsset)
    }

    func showPrevious() {
        guard let selectedIndex, selectedIndex > 0 else { return }
        self.selectedIndex = selectedIndex - 1
        resetFrames()
        loadSelected(presentation: .navigation)
    }

    func showNext() {
        guard let selectedIndex, selectedIndex + 1 < catalog.count else { return }
        self.selectedIndex = selectedIndex + 1
        resetFrames()
        loadSelected(presentation: .navigation)
    }

    func showPreviousFrame() {
        guard canShowPreviousFrame else { return }
        selectFrame(frameIndex - 1, pausesAnimation: true)
    }

    func showNextFrame() {
        guard canShowNextFrame else { return }
        selectFrame(frameIndex + 1, pausesAnimation: true)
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

    func updateRenderViewport(size: CGSize, backingScale: CGFloat) {
        let budget = ImageRenderPolicy.decodeBudget(
            viewport: size,
            backingScale: backingScale
        )
        viewportMaxPixelSize = budget
        requestRender(maxPixelSize: budget)
    }

    func requestRender(maxPixelSize: Int) {
        let demand = min(max(maxPixelSize, 1), ImageRenderPolicy.maximumDecodePixelSize)
        renderMaxPixelSize = demand
        guard demand > loadedMaxPixelSize,
              case .ready = state
        else { return }
        loadSelected(presentation: .refinement)
    }

    private func loadSelected(presentation: ViewerLoadPresentation) {
        loadingTask?.cancel()
        framePlayback.cancel()
        if case let .video(_, playback) = state {
            playback.invalidate()
        }
        if case let .text(_, document) = state, document.isModified {
            document.save()
        }
        guard let asset = currentAsset else {
            state = .empty
            return
        }

        if presentation == .loading {
            state = .loading(asset)
        }
        switch MediaFormatPolicy.kind(for: asset.url) {
        case .video:
            loadVideo(asset, presentation: presentation)
        case .text:
            loadTextDocument(asset, presentation: presentation)
        default:
            loadImage(asset, presentation: presentation)
        }
    }

    private func loadImage(_ asset: ImageAsset, presentation: ViewerLoadPresentation) {
        let requestedFrameIndex = frameIndex
        let requestedMaxPixelSize = renderMaxPixelSize
        loadingTask = Task { [weak self, pipeline] in
            do {
                let preview = requestedFrameIndex == 0
                    ? await pipeline.cachedPreview(asset, frameIndex: requestedFrameIndex)
                    : nil
                if let preview {
                    guard !Task.isCancelled else { return }
                    self?.acceptDecoded(preview, asset: asset, maxPixelSize: ImageRenderPolicy.prefetchMaxPixelSize)
                    if requestedMaxPixelSize <= ImageRenderPolicy.prefetchMaxPixelSize {
                        return
                    }
                }

                let decoded = try await pipeline.decode(
                    asset,
                    frameIndex: requestedFrameIndex,
                    maxPixelSize: requestedMaxPixelSize
                )
                guard let self, !Task.isCancelled,
                      currentAsset?.id == asset.id,
                      frameIndex == requestedFrameIndex
                else { return }
                acceptDecoded(decoded, asset: asset, maxPixelSize: requestedMaxPixelSize)
            } catch {
                guard let self, !Task.isCancelled else { return }
                if presentation != .refinement {
                    state = .failed(asset, error.localizedDescription)
                }
            }
        }
    }

    private func loadVideo(_ asset: ImageAsset, presentation: ViewerLoadPresentation) {
        loadingTask = Task { [weak self] in
            do {
                let playback = try await VideoPlaybackController.load(asset.url)
                guard let self, !Task.isCancelled, currentAsset?.id == asset.id else { return }
                state = .video(asset, playback)
            } catch {
                guard let self, !Task.isCancelled else { return }
                if presentation != .refinement {
                    state = .failed(asset, error.localizedDescription)
                }
            }
        }
    }

    private func loadTextDocument(_ asset: ImageAsset, presentation: ViewerLoadPresentation) {
        loadingTask = Task { [weak self] in
            do {
                let (format, source) = try await TextDocumentLoader.load(asset.url)
                guard let self, !Task.isCancelled, currentAsset?.id == asset.id else { return }
                state = .text(
                    asset,
                    EditableTextDocument(url: asset.url, format: format, source: source)
                )
            } catch {
                guard let self, !Task.isCancelled else { return }
                if presentation != .refinement {
                    state = .failed(asset, error.localizedDescription)
                }
            }
        }
    }

    private func acceptDecoded(_ decoded: DecodedImage, asset: ImageAsset, maxPixelSize: Int) {
        guard decoded.frameIndex == frameIndex else { return }
        loadedMaxPixelSize = maxPixelSize
        frameCount = decoded.frameCount
        isAnimated = decoded.isAnimated
        state = .ready(asset, decoded)
        if isAnimationPlaying {
            schedulePlayback(asset: asset, frame: decoded)
        }
        if prefetchedAssetID != asset.id {
            prefetchedAssetID = asset.id
            neighborPrefetch.prefetch(catalog: catalog, selectedIndex: selectedIndex)
        }
    }

    private func selectFrame(_ index: Int, pausesAnimation: Bool) {
        guard index >= 0, index < frameCount else { return }
        if pausesAnimation, isAnimated {
            isAnimationPlaying = false
        }
        frameIndex = index
        loadedMaxPixelSize = 0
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
        frameIndex = 0
        frameCount = 1
        isAnimated = false
        isAnimationPlaying = true
        loadedMaxPixelSize = 0
        renderMaxPixelSize = viewportMaxPixelSize
        prefetchedAssetID = nil
    }

    private func discoverCatalog(containing selectedURL: URL, selectedAsset: ImageAsset) {
        catalogTask?.cancel()
        catalogTask = Task { [weak self, catalogDiscovery] in
            let discovered = await catalogDiscovery.discover(containing: selectedURL)
            guard let self, !Task.isCancelled, currentAsset?.url == selectedURL else { return }

            var assets = discovered.assets
            if let index = assets.firstIndex(where: { $0.url == selectedURL }) {
                assets[index] = selectedAsset
                catalog = assets
                selectedIndex = index
                neighborPrefetch.prefetch(catalog: catalog, selectedIndex: selectedIndex)
            }
        }
    }
}

extension ViewerModel {
    func presentOpenPanel() {
        let panel = NSOpenPanel()
        panel.title = "Открыть медиафайл"
        panel.prompt = "Открыть"
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            open(url)
        }
    }

    func saveTextDocument() {
        guard case let .text(_, document) = state else { return }
        document.save()
    }

    func revealInFinder(_ asset: ImageAsset) {
        NSWorkspace.shared.activateFileViewerSelecting([asset.url])
    }

    func toggleChrome() {
        showsChrome.toggle()
    }

    var canShowPrevious: Bool {
        guard let selectedIndex else { return false }
        return selectedIndex > 0
    }

    var canShowNext: Bool {
        guard let selectedIndex else { return false }
        return selectedIndex + 1 < catalog.count
    }

    var canShowPreviousFrame: Bool {
        frameIndex > 0
    }

    var canShowNextFrame: Bool {
        frameIndex + 1 < frameCount
    }

    var canTogglePlayback: Bool {
        if case .video = state {
            return true
        }
        return isAnimated
    }

    var canSaveTextDocument: Bool {
        guard case let .text(_, document) = state else { return false }
        return document.isModified
    }
}
