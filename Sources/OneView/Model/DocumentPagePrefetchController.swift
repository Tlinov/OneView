import Foundation

@MainActor
package final class DocumentPagePrefetchController {
    private struct Target: Hashable {
        let assetID: URL
        let frameIndex: Int
        let maxPixelSize: Int
    }

    private let pipeline: RasterPipeline
    private var tasks: [Target: Task<Void, Never>] = [:]

    package init(pipeline: RasterPipeline) {
        self.pipeline = pipeline
    }

    package func prefetchNeighbors(
        of asset: ImageAsset,
        visibleFrame: RasterDecode,
        maxPixelSize: Int = ImageRenderPolicy.prefetchMaxPixelSize
    ) {
        guard visibleFrame.isPaginated else {
            cancel()
            return
        }

        let demand = min(
            max(maxPixelSize, ImageRenderPolicy.prefetchMaxPixelSize),
            ImageRenderPolicy.maximumCacheablePrefetchPixelSize
        )
        let page = visibleFrame.frameIndex
        for target in tasks.keys {
            let neighbor = abs(target.frameIndex - page) == 1 && target.frameIndex < visibleFrame.frameCount
            if !neighbor || target.assetID != asset.id || target.maxPixelSize != demand {
                tasks.removeValue(forKey: target)?.cancel()
            }
        }
        for index in [page + 1, page - 1] where (0 ..< visibleFrame.frameCount).contains(index) {
            let target = Target(assetID: asset.id, frameIndex: index, maxPixelSize: demand)
            guard tasks[target] == nil else { continue }
            tasks[target] = Task(priority: .utility) { [pipeline] in
                guard !Task.isCancelled else { return }
                await pipeline.prefetch(asset, frameIndex: index, maxPixelSize: demand)
            }
        }
    }

    /// Keep a selected page alive until the visible request joins its decode.
    /// Cancelling the last consumer here would discard work between those two calls.
    package func select(_ index: Int, in asset: ImageAsset) {
        for target in tasks.keys where target.assetID != asset.id || target.frameIndex != index {
            tasks.removeValue(forKey: target)?.cancel()
        }
    }

    package func cancel() {
        for task in tasks.values {
            task.cancel()
        }
        tasks.removeAll(keepingCapacity: true)
    }
}
