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
    private let work: Task<Result?, Error>

    init(
        url: URL, resolver: PresentationResolver, repository: PresentationSourceRepository,
        backing: CGFloat, available: CGSize, minimum: CGSize
    ) {
        self.url = url
        work = Task.detached(priority: .userInitiated) {
            guard try await resolver.resolve(url) == .svg else { return nil }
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
            return Result(source: source, image: image, backing: backing)
        }
    }

    deinit { work.cancel() }

    @concurrent
    func value(for requestedURL: URL) async throws -> Result? {
        guard url == requestedURL.standardizedFileURL else { return nil }
        return try await withTaskCancellationHandler {
            let result = try await work.value
            try Task.checkCancellation()
            // The file could have been replaced during window construction.
            guard let result, result.source.sourceFingerprint == FileContentFingerprint.make(for: url)
            else { return nil }
            return result
        } onCancel: { work.cancel() }
    }
}
