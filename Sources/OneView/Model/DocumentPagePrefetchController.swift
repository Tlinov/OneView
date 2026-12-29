import Foundation

@MainActor
package final class DocumentPagePrefetchController {
    private struct Target: Hashable {
        let assetID: URL
        let frameIndex: Int
    }

    private let pipeline: RasterPipeline
    private var tasks: [Target: Task<Void, Never>] = [:]
    private var recheck: Task<Void, Never>?

    package init(pipeline: RasterPipeline) {
        self.pipeline = pipeline
    }

    isolated deinit { cancel() }

    package func prefetchNeighbors(
        of asset: ImageAsset,
        visibleFrame: RasterDecode
    ) {
        guard visibleFrame.isPaginated else {
            cancel()
            return
        }

        let page = visibleFrame.frameIndex
        for target in tasks.keys {
            let neighbor = abs(target.frameIndex - page) == 1 && target.frameIndex < visibleFrame.frameCount
            if !neighbor || target.assetID != asset.id {
                tasks.removeValue(forKey: target)?.cancel()
            }
        }
        recheck?.cancel()
        var running: [Target: Task<Void, Never>] = [:]
        for index in [page + 1, page - 1] where (0 ..< visibleFrame.frameCount).contains(index) {
            let target = Target(assetID: asset.id, frameIndex: index)
            if let task = tasks[target] {
                running[target] = task
            } else {
                request(target, asset: asset)
            }
        }
        // A previous task can still be returning after pressure evicted its
        // pixels. Coalesce repeated demand, then recheck its actual result.
        guard !running.isEmpty else { return }
        recheck = Task(priority: .utility) { [weak self, pipeline] in
            let epoch = await pipeline.resourceBudget.pressureEpoch
            for (target, task) in running {
                await task.value
                guard await pipeline.resourceBudget.pressureEpoch == epoch, !Task.isCancelled else { return }
                self?.request(target, asset: asset)
            }
        }
    }

    private func request(_ target: Target, asset: ImageAsset) {
        tasks[target] = Task(priority: .utility) { [weak self, pipeline] in
            defer { if !Task.isCancelled { self?.tasks[target] = nil } }
            guard !Task.isCancelled,
                  await pipeline.cachedPreview(asset, frameIndex: target.frameIndex) == nil,
                  !Task.isCancelled else { return }
            await pipeline.prefetch(asset, frameIndex: target.frameIndex)
        }
    }

    /// Keep a selected page alive until the visible request joins its decode.
    /// Cancelling the last consumer here would discard work between those two calls.
    package func select(_ index: Int, in asset: ImageAsset) {
        recheck?.cancel()
        for target in tasks.keys where target.assetID != asset.id || target.frameIndex != index {
            tasks.removeValue(forKey: target)?.cancel()
        }
    }

    package func cancel() {
        recheck?.cancel()
        recheck = nil
        for task in tasks.values {
            task.cancel()
        }
        tasks.removeAll(keepingCapacity: true)
    }
}
