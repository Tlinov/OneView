import AppKit
@preconcurrency import AVFoundation
import CoreGraphics
import Foundation

/// The process-wide embedding pipeline. Identical requests coalesce and every
/// returned object is a still frame: animated media never starts implicitly.
public actor OneViewPreviewService {
    public static let shared = OneViewPreviewService()

    private struct RequestKey: Hashable {
        let source: String
        let maximumPixelDimension: Int

        var artifactKey: String {
            "\(source)|\(maximumPixelDimension)"
        }
    }

    private struct CachedFrame {
        let admissionID: UUID
        let artifactID: PresentationResourceBudget.ArtifactID
        let frame: OneViewPreviewFrame
        var accessSequence: UInt64
    }

    private struct RenderedPreview {
        let frame: OneViewPreviewFrame
        let needsFrameCache: Bool
    }

    private struct RenderDependencies {
        let rasterPipeline: RasterPipeline
        let presentationResolver: PresentationResolver
        let pdfRenderer: PDFPreviewRenderer
        let svgRenderer: SVGPreviewRenderer
        let systemPreviewRenderer: QuickLookPreviewRenderer
    }

    private static let maximumCachedFrames = 96

    private let renderDependencies: RenderDependencies
    private let resourceBudget: PresentationResourceBudget
    private let resourceOwnerID = UUID()
    private var cache: [RequestKey: CachedFrame] = [:]
    private var cacheAccessSequence: UInt64 = 0
    private var inFlight: [RequestKey: Task<RenderedPreview, Error>] = [:]

    public init() {
        let resourceBudget = PresentationResourceBudget.shared
        renderDependencies = RenderDependencies(
            rasterPipeline: RasterPipeline(
                resourceBudget: resourceBudget,
                cacheRetention: .passive
            ),
            presentationResolver: PresentationResolver(),
            pdfRenderer: PDFPreviewRenderer(),
            svgRenderer: SVGPreviewRenderer(),
            systemPreviewRenderer: QuickLookPreviewRenderer()
        )
        self.resourceBudget = resourceBudget
    }

    init(
        pipeline: RasterPipeline,
        resourceBudget: PresentationResourceBudget = .shared
    ) {
        renderDependencies = RenderDependencies(
            rasterPipeline: pipeline,
            presentationResolver: PresentationResolver(),
            pdfRenderer: PDFPreviewRenderer(),
            svgRenderer: SVGPreviewRenderer(),
            systemPreviewRenderer: QuickLookPreviewRenderer()
        )
        self.resourceBudget = resourceBudget
    }

    deinit {
        let resourceBudget = resourceBudget
        let resourceOwnerID = resourceOwnerID
        Task { await resourceBudget.retireOwner(resourceOwnerID) }
    }

    public func preview(
        for fileURL: URL,
        maximumPixelDimension: Int = 1024
    ) async throws -> OneViewPreviewFrame {
        let fileURL = fileURL.standardizedFileURL
        let maximumPixelDimension = min(max(maximumPixelDimension, 64), 4096)
        let key = RequestKey(
            source: "\(fileURL.path)|\(FileContentFingerprint.make(for: fileURL))",
            maximumPixelDimension: maximumPixelDimension
        )
        if var cached = cache[key] {
            cacheAccessSequence &+= 1
            cached.accessSequence = cacheAccessSequence
            cache[key] = cached
            await resourceBudget.touch(cached.artifactID)
            return cached.frame
        }
        if let task = inFlight[key] {
            return try await task.value.frame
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
            let rendered = try await task.value
            inFlight[key] = nil
            if rendered.needsFrameCache {
                await cacheFrame(rendered.frame, for: key)
            }
            return rendered.frame
        } catch {
            inFlight[key] = nil
            throw error
        }
    }

    private static func render(
        _ fileURL: URL,
        maximumPixelDimension: Int,
        dependencies: RenderDependencies
    ) async throws -> RenderedPreview {
        switch try await dependencies.presentationResolver.resolve(fileURL) {
        case .raster:
            return try await rasterPreview(
                fileURL,
                maximumPixelDimension: maximumPixelDimension,
                pipeline: dependencies.rasterPipeline
            )
        case .pdf:
            let artifact = try await dependencies.pdfRenderer.render(
                fileURL,
                itemIndex: 0,
                maxPixelSize: maximumPixelDimension,
                priority: .userInitiated
            )
            return RenderedPreview(frame: previewFrame(from: artifact), needsFrameCache: true)
        case .svg:
            let artifact = try await dependencies.svgRenderer.render(
                fileURL,
                itemIndex: 0,
                maxPixelSize: maximumPixelDimension,
                priority: .userInitiated
            )
            return RenderedPreview(frame: previewFrame(from: artifact), needsFrameCache: true)
        case .video:
            return try await RenderedPreview(
                frame: videoPoster(
                    fileURL,
                    maximumPixelDimension: maximumPixelDimension
                ),
                needsFrameCache: true
            )
        case let .text(format):
            return try await textPreview(
                fileURL,
                format: format,
                maximumPixelDimension: maximumPixelDimension
            )
        case .systemPreview:
            let artifact = try await dependencies.systemPreviewRenderer.render(
                fileURL,
                itemIndex: 0,
                maxPixelSize: maximumPixelDimension,
                priority: .userInitiated
            )
            return RenderedPreview(frame: previewFrame(from: artifact), needsFrameCache: true)
        }
    }

    private static func rasterPreview(
        _ fileURL: URL,
        maximumPixelDimension: Int,
        pipeline: RasterPipeline
    ) async throws -> RenderedPreview {
        let decoded = try await pipeline.decode(
            ImageAsset(url: fileURL),
            frameIndex: 0,
            maxPixelSize: maximumPixelDimension,
            priority: .userInitiated
        )
        return RenderedPreview(
            frame: OneViewPreviewFrame(
                image: decoded.image,
                sourceSize: decoded.sourceGeometry.size,
                formatName: decoded.formatName,
                kind: .image,
                pageOrFrameCount: decoded.frameCount
            ),
            needsFrameCache: false
        )
    }

    private static func textPreview(
        _ fileURL: URL,
        format: TextDocumentFormat,
        maximumPixelDimension: Int
    ) async throws -> RenderedPreview {
        let loaded = try await TextDocumentLoader.loadDocument(fileURL)
        let rendered = try await EmbeddingTextPreviewRenderer.render(
            source: loaded.source,
            format: format,
            fileURL: fileURL,
            maximumPixelDimension: maximumPixelDimension
        )
        return RenderedPreview(
            frame: OneViewPreviewFrame(
                image: rendered,
                sourceSize: CGSize(width: rendered.width, height: rendered.height),
                formatName: format.displayName,
                kind: previewKind(for: format)
            ),
            needsFrameCache: true
        )
    }

    private func cacheFrame(_ frame: OneViewPreviewFrame, for key: RequestKey) async {
        cacheAccessSequence &+= 1
        let admissionID = UUID()
        let artifactID = artifactID(for: key, admissionID: admissionID)
        cache[key] = CachedFrame(
            admissionID: admissionID,
            artifactID: artifactID,
            frame: frame,
            accessSequence: cacheAccessSequence
        )
        let admitted = await resourceBudget.admit(
            artifactID,
            cost: frame.image.bytesPerRow * frame.image.height,
            retention: .passive
        ) { [weak self, admissionID] in
            await self?.evictFromBudget(key, admissionID: admissionID)
        }
        guard admitted, cache[key]?.admissionID == admissionID else {
            if cache[key]?.admissionID == admissionID {
                cache[key] = nil
            }
            return
        }
        await pruneCacheIfNeeded()
    }

    private func pruneCacheIfNeeded() async {
        guard cache.count > Self.maximumCachedFrames else { return }
        let removalCount = cache.count - Self.maximumCachedFrames
        let oldestKeys = cache
            .sorted { $0.value.accessSequence < $1.value.accessSequence }
            .prefix(removalCount)
            .map(\.key)
        for key in oldestKeys {
            if let cached = cache.removeValue(forKey: key) {
                await resourceBudget.remove(cached.artifactID)
            }
        }
    }

    private func artifactID(
        for key: RequestKey,
        admissionID: UUID
    ) -> PresentationResourceBudget.ArtifactID {
        PresentationResourceBudget.ArtifactID(
            owner: resourceOwnerID,
            key: "\(key.artifactKey)|\(admissionID.uuidString)"
        )
    }

    private func evictFromBudget(_ key: RequestKey, admissionID: UUID) {
        guard cache[key]?.admissionID == admissionID else { return }
        cache[key] = nil
    }

    private static func previewFrame(from artifact: PassivePreviewArtifact) -> OneViewPreviewFrame {
        OneViewPreviewFrame(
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
    ) async throws -> OneViewPreviewFrame {
        let asset = AVURLAsset(url: fileURL)
        guard try await asset.load(.isPlayable) else {
            throw OneViewPreviewError.renderingFailed
        }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(
            width: maximumPixelDimension,
            height: maximumPixelDimension
        )
        let result = try await generator.image(at: .zero)
        let image = result.image
        return OneViewPreviewFrame(
            image: image,
            sourceSize: CGSize(width: image.width, height: image.height),
            formatName: fileURL.pathExtension.uppercased(),
            kind: .video
        )
    }

    private static func previewKind(for format: TextDocumentFormat) -> OneViewPreviewFrame.Kind {
        switch format {
        case .markdown: .markdown
        case .mermaid: .mermaid
        case .source: .text
        }
    }
}
