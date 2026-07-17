import AppKit
import Foundation
import UniformTypeIdentifiers

@MainActor
final class ViewerModel: ObservableObject {
    enum State {
        case empty
        case loading(ImageAsset)
        case ready(ImageAsset, DecodedImage)
        case failed(ImageAsset, String)
    }

    @Published private(set) var state: State = .empty
    @Published private(set) var catalog: [ImageAsset] = []
    @Published private(set) var selectedIndex: Int?
    @Published private(set) var showsChrome = true
    @Published var isDropTargeted = false

    private let pipeline: ImagePipeline
    private let catalogDiscovery: any FolderCatalogDiscovering
    private var loadingTask: Task<Void, Never>?
    private var catalogTask: Task<Void, Never>?
    private var prefetchTask: Task<Void, Never>?

    init(
        pipeline: ImagePipeline = ImagePipeline(),
        catalogDiscovery: any FolderCatalogDiscovering = FolderCatalogDiscovery()
    ) {
        self.pipeline = pipeline
        self.catalogDiscovery = catalogDiscovery
    }

    var canShowPrevious: Bool {
        guard let selectedIndex else { return false }
        return selectedIndex > 0
    }

    var canShowNext: Bool {
        guard let selectedIndex else { return false }
        return selectedIndex + 1 < catalog.count
    }

    private var currentAsset: ImageAsset? {
        guard let selectedIndex, catalog.indices.contains(selectedIndex) else { return nil }
        return catalog[selectedIndex]
    }

    func presentOpenPanel() {
        let panel = NSOpenPanel()
        panel.title = "Открыть изображение"
        panel.prompt = "Открыть"
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            open(url)
        }
    }

    func open(_ url: URL) {
        guard url.isFileURL else { return }
        let normalizedURL = url.standardizedFileURL
        let selectedAsset = ImageAsset(url: normalizedURL)
        catalog = [selectedAsset]
        selectedIndex = 0
        loadSelected()
        discoverCatalog(containing: normalizedURL, selectedAsset: selectedAsset)
    }

    func showPrevious() {
        guard let selectedIndex, selectedIndex > 0 else { return }
        self.selectedIndex = selectedIndex - 1
        loadSelected()
    }

    func showNext() {
        guard let selectedIndex, selectedIndex + 1 < catalog.count else { return }
        self.selectedIndex = selectedIndex + 1
        loadSelected()
    }

    func revealInFinder(_ asset: ImageAsset) {
        NSWorkspace.shared.activateFileViewerSelecting([asset.url])
    }

    func toggleChrome() {
        showsChrome.toggle()
    }

    func acceptDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first(where: {
            $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
        }) else {
            return false
        }

        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { [weak self] item, _ in
            let url: URL? = if let data = item as? Data {
                URL(dataRepresentation: data, relativeTo: nil)
            } else {
                item as? URL
            }
            guard let url else { return }
            Task { @MainActor [weak self] in self?.open(url) }
        }
        return true
    }

    private func loadSelected() {
        loadingTask?.cancel()
        prefetchTask?.cancel()
        prefetchTask = nil
        guard let asset = currentAsset else {
            state = .empty
            return
        }

        state = .loading(asset)
        loadingTask = Task { [pipeline] in
            do {
                if let preview = await pipeline.cachedPreview(asset) {
                    guard !Task.isCancelled else { return }
                    state = .ready(asset, preview)
                }

                let decoded = try await pipeline.decode(
                    asset,
                    maxPixelSize: ImageRenderPolicy.defaultPreviewMaxPixelSize
                )
                guard !Task.isCancelled else { return }
                state = .ready(asset, decoded)
                prefetchNeighbors()
            } catch {
                guard !Task.isCancelled else { return }
                state = .failed(asset, error.localizedDescription)
            }
        }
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
                prefetchNeighbors()
            }
        }
    }

    private func prefetchNeighbors() {
        prefetchTask?.cancel()
        prefetchTask = nil
        guard let selectedIndex else { return }
        let neighborIndices = [selectedIndex - 1, selectedIndex + 1]
            .filter(catalog.indices.contains)
        let assets = neighborIndices.map { catalog[$0] }
        guard !assets.isEmpty else { return }
        prefetchTask = Task { [pipeline] in
            for asset in assets {
                guard !Task.isCancelled else { return }
                await pipeline.prefetch(asset)
            }
        }
    }
}
