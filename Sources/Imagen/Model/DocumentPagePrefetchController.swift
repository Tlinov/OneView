import Foundation

@MainActor
final class DocumentPagePrefetchController {
    private struct Target: Equatable {
        let assetID: URL
        let frameIndex: Int
        let frameCount: Int
    }

    private let pipeline: ImagePipeline
    private var target: Target?
    private var task: Task<Void, Never>?

    init(pipeline: ImagePipeline) {
        self.pipeline = pipeline
    }

    func prefetchNeighbors(of asset: ImageAsset, visibleFrame: DecodedImage) {
        guard visibleFrame.isPaginated else {
            cancel()
            return
        }

        let nextTarget = Target(
            assetID: asset.id,
            frameIndex: visibleFrame.frameIndex,
            frameCount: visibleFrame.frameCount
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
                    group.addTask {
                        guard !Task.isCancelled else { return }
                        await pipeline.prefetch(
                            asset,
                            frameIndex: index,
                            maxPixelSize: ImageRenderPolicy.prefetchMaxPixelSize
                        )
                    }
                }
            }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        target = nil
    }

    private func neighboringIndices(around index: Int, count: Int) -> [Int] {
        [index + 1, index - 1].filter { 0 ..< count ~= $0 }
    }
}
