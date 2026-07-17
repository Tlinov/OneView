import Foundation

@MainActor
final class NeighborPrefetchController {
    private let pipeline: ImagePipeline
    private var task: Task<Void, Never>?
    private var targetAssetIDs: Set<URL> = []

    init(pipeline: ImagePipeline) {
        self.pipeline = pipeline
    }

    func prefetch(catalog: [ImageAsset], selectedIndex: Int?) {
        let assets = neighboringImages(in: catalog, selectedIndex: selectedIndex)
        let assetIDs = Set(assets.map(\.id))
        guard assetIDs != targetAssetIDs else { return }

        targetAssetIDs = assetIDs
        task?.cancel()
        task = nil
        guard !assets.isEmpty else { return }

        task = Task { [pipeline] in
            await withTaskGroup(of: Void.self) { group in
                for asset in assets {
                    group.addTask {
                        guard !Task.isCancelled else { return }
                        await pipeline.prefetch(asset)
                    }
                }
            }
        }
    }

    private func neighboringImages(
        in catalog: [ImageAsset],
        selectedIndex: Int?
    ) -> [ImageAsset] {
        guard let selectedIndex else { return [] }
        return [selectedIndex - 1, selectedIndex + 1]
            .filter(catalog.indices.contains)
            .map { catalog[$0] }
            .filter { MediaFormatPolicy.kind(for: $0.url) == .image }
    }
}
