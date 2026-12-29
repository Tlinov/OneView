import CoreGraphics

package struct DocumentPagePreviewProvider {
    typealias Thumbnailer = @Sendable (CGImage, Int) -> CGImage?
    typealias PageRenderer = @Sendable (ImageAsset, Int, Int) async -> CGImage?

    private let renderPage: PageRenderer
    private let thumbnailer: Thumbnailer

    package init(pipeline: RasterPipeline) {
        self.init(
            pipeline: pipeline,
            resolver: PresentationResolver(),
            pdfRenderer: PDFDocumentStore.shared,
            thumbnailer: RasterBitmapTransform.thumbnail
        )
    }

    init(
        pipeline: RasterPipeline,
        resolver: PresentationResolver = PresentationResolver(),
        pdfRenderer: PDFDocumentStore = .shared,
        thumbnailer: @escaping Thumbnailer = RasterBitmapTransform.thumbnail
    ) {
        renderPage = { asset, index, demand in
            guard let plan = try? await resolver.resolve(asset.url) else { return nil }
            switch plan {
            case .raster:
                return try? await pipeline.decode(
                    asset,
                    frameIndex: index,
                    maxPixelSize: demand,
                    priority: .utility
                ).image
            case .pdf:
                return try? await pdfRenderer.render(
                    asset.url,
                    itemIndex: index,
                    maxPixelSize: demand,
                    priority: .utility
                ).image
            case .svg, .video, .text, .systemPreview:
                return nil
            }
        }
        self.thumbnailer = thumbnailer
    }

    init(
        renderPage: @escaping PageRenderer,
        thumbnailer: @escaping Thumbnailer = RasterBitmapTransform.thumbnail
    ) {
        self.renderPage = renderPage
        self.thumbnailer = thumbnailer
    }

    package func image(
        for asset: ImageAsset,
        at index: Int,
        maxPixelSize: Int
    ) async -> CGImage? {
        guard index >= 0 else { return nil }
        let demand = max(maxPixelSize, 1)
        let decoded = await renderPage(asset, index, demand)
        guard let decoded, !Task.isCancelled else { return nil }
        let pixelLimit = demand
        guard max(decoded.width, decoded.height) > pixelLimit else {
            return decoded
        }
        let worker = Task.detached(priority: .utility) { [thumbnailer] in
            guard !Task.isCancelled else { return nil as CGImage? }
            let image = thumbnailer(decoded, pixelLimit)
            return Task.isCancelled ? nil : image
        }
        let image = await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
        return Task.isCancelled ? nil : image
    }
}
