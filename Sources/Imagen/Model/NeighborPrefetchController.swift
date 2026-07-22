import Foundation

@MainActor
final class NeighborPrefetchController {
    typealias PrefetchAsset = @Sendable (_ asset: ImageAsset, _ maxPixelSize: Int) async -> Void

    private let prefetchAsset: PrefetchAsset
    private var task: Task<Void, Never>?
    private var targetAssetIDs: Set<URL> = []
    private var targetMaxPixelSize = 0

    init(prefetchAsset: @escaping PrefetchAsset) {
        self.prefetchAsset = prefetchAsset
    }

    convenience init(pipeline: ImagePipeline) {
        self.init { asset, maxPixelSize in
            await pipeline.prefetch(asset, maxPixelSize: maxPixelSize)
        }
    }

    func prefetch(catalog: [ImageAsset], selectedIndex: Int?, maxPixelSize: Int) {
        let assets = neighboringImages(in: catalog, selectedIndex: selectedIndex)
        let assetIDs = Set(assets.map(\.id))
        let demand = max(maxPixelSize, ImageRenderPolicy.prefetchMaxPixelSize)
        guard assetIDs != targetAssetIDs || demand > targetMaxPixelSize else { return }

        targetAssetIDs = assetIDs
        targetMaxPixelSize = demand
        task?.cancel()
        task = nil
        guard !assets.isEmpty else { return }

        task = Task { [prefetchAsset] in
            await withTaskGroup(of: Void.self) { group in
                for asset in assets {
                    group.addTask(priority: .utility) {
                        guard !Task.isCancelled else { return }
                        await prefetchAsset(asset, demand)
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
