import Foundation

@MainActor
final class NeighborPrefetchController {
    private let pipeline: ImagePipeline
    private var task: Task<Void, Never>?

    init(pipeline: ImagePipeline) {
        self.pipeline = pipeline
    }

    func prefetch(catalog: [ImageAsset], selectedIndex: Int?) {
        task?.cancel()
        task = nil
        guard let selectedIndex else { return }
        let assets = [selectedIndex - 1, selectedIndex + 1]
            .filter(catalog.indices.contains)
            .map { catalog[$0] }
            .filter { MediaFormatPolicy.kind(for: $0.url) == .image }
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
}
