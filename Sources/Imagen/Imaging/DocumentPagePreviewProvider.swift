import CoreGraphics

struct DocumentPagePreviewProvider {
    private let pipeline: ImagePipeline

    init(pipeline: ImagePipeline) {
        self.pipeline = pipeline
    }

    func image(
        for asset: ImageAsset,
        at index: Int,
        maxPixelSize: Int
    ) async -> CGImage? {
        guard index >= 0 else { return nil }
        let decoded = try? await pipeline.decode(
            asset,
            frameIndex: index,
            maxPixelSize: max(maxPixelSize, 1)
        )
        guard !Task.isCancelled else { return nil }
        return decoded?.image
    }
}
