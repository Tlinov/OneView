import CoreGraphics
import Foundation

struct OneViewPassivePreviewRequest {
    let fileURL: URL
    let maximumPixelDimension: Int
    let priority: TaskPriority
    var pressureEpoch: UInt64?
}

struct OneViewPassivePreviewResult {
    let frame: OneViewPreviewFrame
    let needsFrameCache: Bool
}

struct PassivePreviewRendererSet {
    let pdf: any PassivePreviewRendering
    let svg: any PassivePreviewRendering
    let system: any PassivePreviewRendering
    let videoPoster: any PassiveVideoPosterRendering

    static let production = PassivePreviewRendererSet(
        pdf: PDFDocumentStore.shared,
        svg: SVGPreviewRenderer(),
        system: QuickLookPreviewRenderer(),
        videoPoster: AVFoundationVideoPosterRenderer()
    )
}

/// Resolves one file family and produces exactly one bounded still result.
/// Native interactive controllers never enter this passive path.
struct OneViewPassivePreviewPipeline {
    private let rasterPipeline: RasterPipeline
    private let resolver: PresentationResolver
    private let renderers: PassivePreviewRendererSet
    private let memoryBudget: PresentationMemoryBudget
    private let memoryPolicy: PassivePreviewWorkingSetPolicy

    init(
        rasterPipeline: RasterPipeline,
        memoryBudget: PresentationMemoryBudget,
        resolver: PresentationResolver = PresentationResolver(),
        renderers: PassivePreviewRendererSet = .production
    ) {
        self.rasterPipeline = rasterPipeline
        self.memoryBudget = memoryBudget
        self.resolver = resolver
        self.renderers = renderers
        memoryPolicy = PassivePreviewWorkingSetPolicy()
    }

    func render(
        _ request: OneViewPassivePreviewRequest
    ) async throws -> OneViewPassivePreviewResult {
        let plan = try await resolver.resolve(request.fileURL)
        return switch plan {
        case .raster:
            try await renderRaster(request)
        case .pdf:
            try await renderPDF(request)
        case .svg:
            try await renderDocument(request, plan: plan, with: renderers.svg)
        case .video:
            try await renderVideo(request)
        case let .text(format):
            try await renderText(request, format: format)
        case .systemPreview:
            try await renderDocument(request, plan: plan, with: renderers.system)
        }
    }
}

private extension OneViewPassivePreviewPipeline {
    func renderRaster(
        _ request: OneViewPassivePreviewRequest
    ) async throws -> OneViewPassivePreviewResult {
        let decoded = try await rasterPipeline.decode(
            ImageAsset(url: request.fileURL),
            frameIndex: 0,
            maxPixelSize: request.maximumPixelDimension,
            priority: request.priority,
            pressureEpoch: request.pressureEpoch
        )
        try Task.checkCancellation()
        let limit = request.maximumPixelDimension
        let resized = max(decoded.image.width, decoded.image.height) > limit
        @Sendable func result() throws -> OneViewPassivePreviewResult {
            guard let image = RasterBitmapTransform.thumbnail(decoded.image, maxPixelSize: limit)
            else { throw OneViewPreviewError.renderingFailed }
            return OneViewPassivePreviewResult(
                frame: OneViewPreviewFrame(
                    image: image,
                    sourceSize: decoded.sourceGeometry.size,
                    formatName: decoded.formatName,
                    kind: .image,
                    pageOrFrameCount: decoded.frameCount
                ),
                needsFrameCache: resized
            )
        }
        // A dominating cache entry or shared decode can exceed the client's
        // maximum. Only a distinct downsampled bitmap needs another cache entry.
        guard resized else { return try result() }
        return try await memoryBudget.withReservation(
            cost: 2 * limit * limit * max(8, decoded.image.bitsPerPixel / 8),
            priority: .init(previewPriority: request.priority)
        ) {
            try Task.checkCancellation()
            return try result()
        }
    }

    func renderDocument(
        _ request: OneViewPassivePreviewRequest,
        plan: PresentationPlan,
        with renderer: any PassivePreviewRendering
    ) async throws -> OneViewPassivePreviewResult {
        try await reserve(request, plan: plan) {
            let artifact = try await renderer.render(PassivePreviewRequest(
                url: request.fileURL,
                itemIndex: 0,
                maxPixelSize: request.maximumPixelDimension,
                priority: request.priority
            ))
            return OneViewPassivePreviewResult(
                frame: Self.frame(from: artifact),
                needsFrameCache: true
            )
        }
    }

    /// PDFDocumentStore owns the parse reservation and starts the output-pixel
    /// reservation only after parsing has completed. Wrapping it in the generic
    /// source reservation would reserve pixels while waiting for a parse that
    /// needs the same process budget, creating a capacity deadlock for large
    /// documents.
    func renderPDF(
        _ request: OneViewPassivePreviewRequest
    ) async throws -> OneViewPassivePreviewResult {
        let artifact = try await renderers.pdf.render(PassivePreviewRequest(
            url: request.fileURL,
            itemIndex: 0,
            maxPixelSize: request.maximumPixelDimension,
            priority: request.priority
        ))
        return OneViewPassivePreviewResult(
            frame: Self.frame(from: artifact),
            needsFrameCache: true
        )
    }

    func renderVideo(
        _ request: OneViewPassivePreviewRequest
    ) async throws -> OneViewPassivePreviewResult {
        try await reserve(request, plan: .video) {
            let poster = try await renderers.videoPoster.renderPoster(request)
            return OneViewPassivePreviewResult(
                frame: OneViewPreviewFrame(
                    image: poster.image,
                    sourceSize: poster.sourceSize,
                    formatName: poster.formatName,
                    kind: .video
                ),
                needsFrameCache: true
            )
        }
    }

    func renderText(
        _ request: OneViewPassivePreviewRequest,
        format: TextDocumentFormat
    ) async throws -> OneViewPassivePreviewResult {
        let document: TextDocumentLoader.LoadedDocument
        do {
            document = try await TextDocumentLoader.loadDocument(
                request.fileURL, priority: request.priority, memoryBudget: memoryBudget,
                workPriority: .init(previewPriority: request.priority)
            )
        } catch CocoaError.fileReadInapplicableStringEncoding {
            return try await renderDocument(request, plan: .systemPreview, with: renderers.system)
        }
        let workingBytes = memoryPolicy.textRenderWorkingBytes(
            document.source,
            maximumPixelDimension: request.maximumPixelDimension
        )
        return try await memoryBudget.withReservation(
            cost: workingBytes,
            priority: .init(previewPriority: request.priority)
        ) {
            let image = try await EmbeddingTextPreviewRenderer.render(
                source: document.source,
                format: format,
                fileURL: request.fileURL,
                maximumPixelDimension: request.maximumPixelDimension
            )
            return OneViewPassivePreviewResult(
                frame: OneViewPreviewFrame(
                    image: image,
                    sourceSize: CGSize(width: image.width, height: image.height),
                    formatName: format.displayName,
                    kind: Self.previewKind(for: format)
                ),
                needsFrameCache: true
            )
        }
    }

    func reserve(
        _ request: OneViewPassivePreviewRequest,
        plan: PresentationPlan,
        operation: @escaping @Sendable () async throws -> OneViewPassivePreviewResult
    ) async throws -> OneViewPassivePreviewResult {
        let workingBytes = try memoryPolicy.workingBytes(
            for: request.fileURL,
            plan: plan,
            maximumPixelDimension: request.maximumPixelDimension
        )
        return try await memoryBudget.withReservation(
            cost: workingBytes,
            priority: .init(previewPriority: request.priority),
            operation: operation
        )
    }

    static func frame(from artifact: PassivePreviewArtifact) -> OneViewPreviewFrame {
        OneViewPreviewFrame(
            image: artifact.image,
            sourceSize: artifact.sourceGeometry.size,
            formatName: artifact.formatName,
            kind: .image,
            pageOrFrameCount: artifact.itemCount
        )
    }

    static func previewKind(for format: TextDocumentFormat) -> OneViewPreviewFrame.Kind {
        switch format {
        case .markdown: .markdown
        case .mermaid: .mermaid
        case .source: .text
        }
    }
}
