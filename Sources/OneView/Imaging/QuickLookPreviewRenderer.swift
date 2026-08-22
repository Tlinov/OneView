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
                race.resolve(.failure(CancellationError()))
            } catch let error as PresentationPreparationError {
                race.resolve(.failure(error))
            } catch {
                race.resolve(.failure(PresentationPreparationError.renderingFailed))
            }
        }
        let deadline = Task {
            do {
                try await Task.sleep(for: responseTimeout)
                race.resolve(.failure(PresentationPreparationError.timedOut))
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
            race.resolve(.failure(CancellationError()))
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
        let request = QuickLookRequestBox(QLThumbnailGenerator.Request(
            fileAt: url,
            size: size,
            scale: 1,
            representationTypes: .thumbnail
        ))
        let representation = try await withTaskCancellationHandler {
            try await QLThumbnailGenerator.shared.generateBestRepresentation(for: request.value)
        } onCancel: {
            QLThumbnailGenerator.shared.cancel(request.value)
        }
        return representation.cgImage
    }
}

private final class QuickLookDecodeRace: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<CGImage, Error>?
    private var result: Result<CGImage, Error>?

    func wait() async throws -> CGImage {
        try await withCheckedThrowingContinuation { continuation in
            let resolved: Result<CGImage, Error>? = lock.withLock {
                if let result = self.result { return result }
                self.continuation = continuation
                return nil
            }
            if let resolved {
                continuation.resume(with: resolved)
            }
        }
    }

    func resolve(_ result: Result<CGImage, Error>) {
        let continuation = lock.withLock {
            guard self.result == nil else { return nil as CheckedContinuation<CGImage, Error>? }
            self.result = result
            defer { self.continuation = nil }
            return self.continuation
        }
        continuation?.resume(with: result)
    }
}

private final class QuickLookRequestBox: @unchecked Sendable {
    let value: QLThumbnailGenerator.Request

    init(_ value: QLThumbnailGenerator.Request) {
        self.value = value
    }
}
