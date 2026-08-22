import AppKit
@preconcurrency import AVFoundation
import CoreGraphics
import Foundation

/// The process-wide embedding pipeline. Identical requests coalesce and every
/// returned object is a still frame: animated media never starts implicitly.
public actor ImagenPreviewService {
    public static let shared = ImagenPreviewService()

    private struct RequestKey: Hashable {
        let source: String
        let maximumPixelDimension: Int

        var cacheKey: NSString {
            "\(source)|\(maximumPixelDimension)" as NSString
        }
    }

    private struct RenderDependencies {
        let rasterPipeline: RasterPipeline
        let presentationResolver: PresentationResolver
        let pdfRenderer: PDFPreviewRenderer
        let svgRenderer: SVGPreviewRenderer
        let systemPreviewRenderer: QuickLookPreviewRenderer
    }

    private let renderDependencies: RenderDependencies
    private let cache = NSCache<NSString, PreviewFrameBox>()
    private var inFlight: [RequestKey: Task<ImagenPreviewFrame, Error>] = [:]

    public init() {
        renderDependencies = RenderDependencies(
            rasterPipeline: RasterPipeline(),
            presentationResolver: PresentationResolver(),
            pdfRenderer: PDFPreviewRenderer(),
            svgRenderer: SVGPreviewRenderer(),
            systemPreviewRenderer: QuickLookPreviewRenderer()
        )
        cache.countLimit = 96
        cache.totalCostLimit = 192 * 1024 * 1024
    }

    init(pipeline: RasterPipeline) {
        renderDependencies = RenderDependencies(
            rasterPipeline: pipeline,
            presentationResolver: PresentationResolver(),
            pdfRenderer: PDFPreviewRenderer(),
            svgRenderer: SVGPreviewRenderer(),
            systemPreviewRenderer: QuickLookPreviewRenderer()
        )
        cache.countLimit = 96
        cache.totalCostLimit = 192 * 1024 * 1024
    }

    public func preview(
        for fileURL: URL,
        maximumPixelDimension: Int = 1024
    ) async throws -> ImagenPreviewFrame {
        let fileURL = fileURL.standardizedFileURL
        let maximumPixelDimension = min(max(maximumPixelDimension, 64), 4096)
        let key = RequestKey(
            source: "\(fileURL.path)|\(FileContentFingerprint.make(for: fileURL))",
            maximumPixelDimension: maximumPixelDimension
        )
        if let cached = cache.object(forKey: key.cacheKey)?.frame {
            return cached
        }
        if let task = inFlight[key] {
            return try await task.value
        }

        let renderDependencies = renderDependencies
        let task = Task {
            try await Self.render(
                fileURL,
                maximumPixelDimension: maximumPixelDimension,
                dependencies: renderDependencies
            )
        }
        inFlight[key] = task
        do {
            let frame = try await task.value
            inFlight[key] = nil
            let cost = frame.image.bytesPerRow * frame.image.height
            if cost <= cache.totalCostLimit / 3 {
                cache.setObject(PreviewFrameBox(frame), forKey: key.cacheKey, cost: cost)
            }
            return frame
        } catch {
            inFlight[key] = nil
            throw error
        }
    }

    private static func render(
        _ fileURL: URL,
        maximumPixelDimension: Int,
        dependencies: RenderDependencies
    ) async throws -> ImagenPreviewFrame {
        switch try await dependencies.presentationResolver.resolve(fileURL) {
        case .raster:
            let decoded = try await dependencies.rasterPipeline.decode(
                ImageAsset(url: fileURL),
                frameIndex: 0,
                maxPixelSize: maximumPixelDimension,
                priority: .userInitiated
            )
            return ImagenPreviewFrame(
                image: decoded.image,
                sourceSize: decoded.sourceGeometry.size,
                formatName: decoded.formatName,
                kind: .image,
                pageOrFrameCount: decoded.frameCount
            )
        case .pdf:
            let artifact = try await dependencies.pdfRenderer.render(
                fileURL,
                itemIndex: 0,
                maxPixelSize: maximumPixelDimension,
                priority: .userInitiated
            )
            return previewFrame(from: artifact)
        case .svg:
            let artifact = try await dependencies.svgRenderer.render(
                fileURL,
                itemIndex: 0,
                maxPixelSize: maximumPixelDimension,
                priority: .userInitiated
            )
            return previewFrame(from: artifact)
        case .video:
            return try await videoPoster(
                fileURL,
                maximumPixelDimension: maximumPixelDimension
            )
        case let .text(format):
            let loaded = try await TextDocumentLoader.loadDocument(fileURL)
            let rendered = try await EmbeddingTextPreviewRenderer.render(
                source: loaded.source,
                format: format,
                fileURL: fileURL,
                maximumPixelDimension: maximumPixelDimension
            )
            return ImagenPreviewFrame(
                image: rendered,
                sourceSize: CGSize(width: rendered.width, height: rendered.height),
                formatName: format.displayName,
                kind: previewKind(for: format)
            )
        case .systemPreview:
            let artifact = try await dependencies.systemPreviewRenderer.render(
                fileURL,
                itemIndex: 0,
                maxPixelSize: maximumPixelDimension,
                priority: .userInitiated
            )
            return previewFrame(from: artifact)
        }
    }

    private static func previewFrame(from artifact: PassivePreviewArtifact) -> ImagenPreviewFrame {
        ImagenPreviewFrame(
            image: artifact.image,
            sourceSize: artifact.sourceGeometry.size,
            formatName: artifact.formatName,
            kind: .image,
            pageOrFrameCount: artifact.itemCount
        )
    }

    private static func videoPoster(
        _ fileURL: URL,
        maximumPixelDimension: Int
    ) async throws -> ImagenPreviewFrame {
        let asset = AVURLAsset(url: fileURL)
        guard try await asset.load(.isPlayable) else {
            throw ImagenPreviewError.renderingFailed
        }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(
            width: maximumPixelDimension,
            height: maximumPixelDimension
        )
        let result = try await generator.image(at: .zero)
        let image = result.image
        return ImagenPreviewFrame(
            image: image,
            sourceSize: CGSize(width: image.width, height: image.height),
            formatName: fileURL.pathExtension.uppercased(),
            kind: .video
        )
    }

    private static func previewKind(for format: TextDocumentFormat) -> ImagenPreviewFrame.Kind {
        switch format {
        case .markdown: .markdown
        case .mermaid: .mermaid
        case .source: .text
        }
    }
}

private final class PreviewFrameBox: @unchecked Sendable {
    let frame: ImagenPreviewFrame

    init(_ frame: ImagenPreviewFrame) {
        self.frame = frame
    }
}
