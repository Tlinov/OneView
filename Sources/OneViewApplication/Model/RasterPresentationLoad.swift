import OneView

enum RasterPresentationLoad {
    static func decode(
        _ asset: ImageAsset,
        frameIndex: Int,
        maxPixelSize: Int,
        intent: ViewerModel.LoadPresentation,
        pipeline: RasterPipeline,
        sourceFingerprint: String? = nil
    ) async throws -> RasterDecode {
        switch intent {
        case .navigation, .changedRaster:
            try await pipeline.decode(
                asset,
                frameIndex: frameIndex,
                maxPixelSize: maxPixelSize
            )
        case .reload:
            try await pipeline.reload(
                asset,
                frameIndex: frameIndex,
                maxPixelSize: maxPixelSize
            )
        case .refinement:
            try await PresentationInstrumentation.measure("RefineRaster") {
                try await pipeline.decode(
                    asset,
                    frameIndex: frameIndex,
                    maxPixelSize: maxPixelSize,
                    matchingSourceFingerprint: sourceFingerprint
                )
            }
        }
    }
}
