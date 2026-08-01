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

    private let pipeline: ImagePipeline
    private let cache = NSCache<NSString, PreviewFrameBox>()
    private var inFlight: [RequestKey: Task<ImagenPreviewFrame, Error>] = [:]

    public init() {
        pipeline = ImagePipeline()
        cache.countLimit = 96
        cache.totalCostLimit = 192 * 1024 * 1024
    }

    init(pipeline: ImagePipeline) {
        self.pipeline = pipeline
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

        let pipeline = pipeline
        let task = Task {
            try await Self.render(
                fileURL,
                maximumPixelDimension: maximumPixelDimension,
                pipeline: pipeline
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
        pipeline: ImagePipeline
    ) async throws -> ImagenPreviewFrame {
        guard let kind = MediaFormatPolicy.kind(for: fileURL) else {
            throw ImagenPreviewError.unsupported
        }
        switch kind {
        case .image:
            let decoded = try await pipeline.decode(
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
        }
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
        case .plainText: .text
        }
    }
}

private final class PreviewFrameBox: @unchecked Sendable {
    let frame: ImagenPreviewFrame

    init(_ frame: ImagenPreviewFrame) {
        self.frame = frame
    }
}
