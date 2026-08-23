import OneView

enum RasterPresentationLoad {
    static func decode(
        _ asset: ImageAsset,
        frameIndex: Int,
        maxPixelSize: Int,
        intent: ViewerModel.LoadPresentation,
        pipeline: RasterPipeline
    ) async throws -> RasterDecode {
        switch intent {
        case .navigation:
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
                    maxPixelSize: maxPixelSize
                )
            }
        }
    }
}
