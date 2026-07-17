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
    @Published var showsDetails = true
    @Published var isDropTargeted = false
    @Published private(set) var canvasCommand = CanvasCommandRequest(command: .fit)

    private let pipeline: ImagePipeline
    private var loadingTask: Task<Void, Never>?

    init(pipeline: ImagePipeline = ImagePipeline()) {
        self.pipeline = pipeline
    }

    var canShowPrevious: Bool {
        guard let selectedIndex else { return false }
        return selectedIndex > 0
    }

    var canShowNext: Bool {
        guard let selectedIndex else { return false }
        return selectedIndex + 1 < catalog.count
    }

    var currentAsset: ImageAsset? {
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
        let folderCatalog = FolderCatalog(containing: normalizedURL)
        catalog = folderCatalog.assets
        selectedIndex = catalog.firstIndex(where: { $0.url == normalizedURL })

        if selectedIndex == nil {
            let asset = ImageAsset(url: normalizedURL)
            catalog = [asset]
            selectedIndex = 0
        }
        loadSelected()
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

    func controlCanvas(_ command: CanvasCommand) {
        canvasCommand = CanvasCommandRequest(command: command)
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
        guard let asset = currentAsset else {
            state = .empty
            return
        }

        state = .loading(asset)
        canvasCommand = CanvasCommandRequest(command: .fit)
        loadingTask = Task { [pipeline] in
            do {
                if let preview = await pipeline.cachedPreview(asset) {
                    guard !Task.isCancelled else { return }
                    state = .ready(asset, preview)
                }

                let decoded = try await pipeline.decode(
                    asset,
                    maxPixelSize: RenderPolicy.defaultPreviewMaxPixelSize
                )
                guard !Task.isCancelled else { return }
                state = .ready(asset, decoded)
                prefetchNeighbors(using: pipeline)
            } catch {
                guard !Task.isCancelled else { return }
                state = .failed(asset, error.localizedDescription)
            }
        }
    }

    private func prefetchNeighbors(using pipeline: ImagePipeline) {
        guard let selectedIndex else { return }
        let neighborIndices = [selectedIndex - 1, selectedIndex + 1]
            .filter(catalog.indices.contains)
        let assets = neighborIndices.map { catalog[$0] }
        Task {
            for asset in assets {
                await pipeline.prefetch(asset)
            }
        }
    }
}
