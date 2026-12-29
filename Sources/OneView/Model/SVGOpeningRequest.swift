import CoreGraphics
import Foundation
import IOSurface

/// One actual open command, received before its window exists. Read the
/// selected file while AppKit builds the window. No browser, neighboring
/// document or process is prepared speculatively.
package final class SVGOpeningRequest: Sendable {
    struct Result {
        let source: SVGPreparedSource
        let image: IOSurface?
        let backing: CGFloat
    }

    private let url: URL
    private enum Attempt {
        case prepared(Result?)
        case failed(fingerprint: String, error: any Error)
    }

    private let work: Task<Attempt, Never>

    init(
        url: URL, resolver: PresentationResolver, repository: PresentationSourceRepository,
        backing: CGFloat, available: CGSize, minimum: CGSize
    ) {
        self.url = url
        work = Task.detached(priority: .userInitiated) {
            let fingerprint = FileContentFingerprint.make(for: url)
            do {
                guard try await resolver.resolve(url) == .svg else { return .prepared(nil) }
                try Task.checkCancellation()
                let source = try await repository.takeSVG(url)
                try Task.checkCancellation()
                let size = source.sourceGeometry.size
                var image: IOSurface?
                let fits = size.width >= minimum.width && size.height >= minimum.height
                    && size.width <= available.width && size.height <= available.height
                if let vector = source.vector, fits {
                    do {
                        image = try await vector.render(
                            size: size, backing: backing, magnification: 1, budget: repository.resourceBudget
                        )
                    } catch PresentationMemoryError.transientLimitExceeded {
                        // The document renderer can still accept this file.
                    }
                }
                return .prepared(Result(source: source, image: image, backing: backing))
            } catch {
                return .failed(fingerprint: fingerprint, error: error)
            }
        }
    }

    deinit { work.cancel() }

    @concurrent
    func value(for requestedURL: URL) async throws -> Result? {
        guard url == requestedURL.standardizedFileURL else { return nil }
        return try await withTaskCancellationHandler {
            let attempt = await work.value
            try Task.checkCancellation()
            // The file can change during launch. Neither a frame nor a read
            // error from the superseded file owns the new selection.
            switch attempt {
            case let .prepared(result):
                guard let result, result.source.sourceFingerprint == FileContentFingerprint.make(for: url)
                else { return nil }
                return result
            case let .failed(fingerprint, error):
                if error is CancellationError { throw error }
                guard fingerprint == FileContentFingerprint.make(for: url) else { return nil }
                throw error
            }
        } onCancel: { work.cancel() }
    }
}
