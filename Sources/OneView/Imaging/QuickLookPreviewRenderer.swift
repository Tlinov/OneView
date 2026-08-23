import AppKit
import Foundation
@preconcurrency import QuickLookThumbnailing

struct QuickLookPreviewRenderer: PassivePreviewRendering {
    typealias Generator = @Sendable (URL, CGSize) async throws -> CGImage

    private let responseTimeout: Duration
    private let generate: Generator

    init(
        responseTimeout: Duration = .seconds(4),
        generate: @escaping Generator = Self.generateThumbnail
    ) {
        self.responseTimeout = responseTimeout
        self.generate = generate
    }

    /// Quick Look — fallback для редких форматов: просить у системного генератора
    /// растеризацию сверх 4096 px дорого и бессмысленно для превью-контента.
    static let maximumThumbnailPixelSize = 4096

    func render(_ request: PassivePreviewRequest) async throws -> PassivePreviewArtifact {
        guard request.itemIndex == 0 else { throw PresentationPreparationError.unsupported }
        let clamped = min(request.maxPixelSize, Self.maximumThumbnailPixelSize)
        let size = CGSize(width: clamped, height: clamped)
        let race = QuickLookDecodeRace()
        let decoding = Task { [generate] in
            do {
                try await race.resolve(.success(generate(request.url, size)))
            } catch is CancellationError {
                await race.resolve(.failure(CancellationError()))
            } catch let error as PresentationPreparationError {
                await race.resolve(.failure(error))
            } catch {
                await race.resolve(.failure(PresentationPreparationError.renderingFailed))
            }
        }
        let deadline = Task {
            do {
                try await Task.sleep(for: responseTimeout)
                await race.resolve(.failure(PresentationPreparationError.timedOut))
            } catch {
                return
            }
        }

        let image = try await withTaskCancellationHandler {
            defer {
                decoding.cancel()
                deadline.cancel()
            }
            return try await race.wait()
        } onCancel: {
            decoding.cancel()
            deadline.cancel()
            Task { await race.resolve(.failure(CancellationError())) }
        }
        return PassivePreviewArtifact(
            image: image,
            sourceGeometry: .inferredPoints(CGSize(width: image.width, height: image.height)),
            formatName: request.url.pathExtension.uppercased(),
            itemIndex: 0,
            itemCount: 1
        )
    }

    private static func generateThumbnail(url: URL, size: CGSize) async throws -> CGImage {
        let request = QuickLookRequestOwner(QLThumbnailGenerator.Request(
            fileAt: url,
            size: size,
            scale: 1,
            representationTypes: .thumbnail
        ))
        return try await withTaskCancellationHandler {
            try await request.generate()
        } onCancel: {
            Task { await request.cancel() }
        }
    }
}

private actor QuickLookDecodeRace {
    private var continuation: CheckedContinuation<CGImage, Error>?
    private var result: Result<CGImage, Error>?

    func wait() async throws -> CGImage {
        try await withCheckedThrowingContinuation { continuation in
            if let result {
                continuation.resume(with: result)
                return
            }
            self.continuation = continuation
        }
    }

    func resolve(_ result: Result<CGImage, Error>) {
        guard self.result == nil else { return }
        self.result = result
        let continuation = continuation
        self.continuation = nil
        continuation?.resume(with: result)
    }
}

private actor QuickLookRequestOwner {
    private let request: QLThumbnailGenerator.Request

    init(_ request: QLThumbnailGenerator.Request) {
        self.request = request
    }

    func generate() async throws -> CGImage {
        try await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).cgImage
    }

    func cancel() {
        QLThumbnailGenerator.shared.cancel(request)
    }
}
