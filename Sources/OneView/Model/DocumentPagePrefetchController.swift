import Foundation

@MainActor
package final class DocumentPagePrefetchController {
    private struct Target: Equatable {
        let assetID: URL
        let frameIndex: Int
        let frameCount: Int
        let maxPixelSize: Int
    }

    private let pipeline: RasterPipeline
    private var target: Target?
    private var task: Task<Void, Never>?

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
        let nextTarget = Target(
            assetID: asset.id,
            frameIndex: visibleFrame.frameIndex,
            frameCount: visibleFrame.frameCount,
            maxPixelSize: demand
        )
        guard nextTarget != target else { return }

        cancel()
        target = nextTarget
        let indices = neighboringIndices(
            around: visibleFrame.frameIndex,
            count: visibleFrame.frameCount
        )
        task = Task { [pipeline] in
            await withTaskGroup(of: Void.self) { group in
                for index in indices {
                    group.addTask(priority: .utility) {
                        guard !Task.isCancelled else { return }
                        await pipeline.prefetch(
                            asset,
                            frameIndex: index,
                            maxPixelSize: demand
                        )
                    }
                }
            }
        }
    }

    package func cancel() {
        task?.cancel()
        task = nil
        target = nil
    }

    private func neighboringIndices(around index: Int, count: Int) -> [Int] {
        [index + 1, index - 1].filter { 0 ..< count ~= $0 }
    }
}
