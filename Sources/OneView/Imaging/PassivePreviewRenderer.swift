import CoreGraphics
import Foundation

/// A raster artifact requested explicitly by a passive surface. It carries the
/// source geometry and item count without pretending that the source itself is
/// a raster presentation.
struct PassivePreviewArtifact: @unchecked Sendable {
    let image: CGImage
    let sourceGeometry: ImageSourceGeometry
    let formatName: String
    let itemIndex: Int
    let itemCount: Int
}

struct PassivePreviewRequest {
    let url: URL
    let itemIndex: Int
    let maxPixelSize: Int
    let priority: TaskPriority
}

protocol PassivePreviewRendering: Sendable {
    func render(_ request: PassivePreviewRequest) async throws -> PassivePreviewArtifact
}

/// The one byte estimate for a bounded passive raster output. Source parsing
/// belongs to each format owner; this policy accounts only the pixels that all
/// passive renderers eventually create.
struct PassivePreviewOutputMemoryPolicy {
    func workingBytes(maximumPixelDimension: Int) -> Int {
        let dimension = max(maximumPixelDimension, 1)
        let (pixels, pixelOverflow) = dimension.multipliedReportingOverflow(by: dimension)
        guard !pixelOverflow else { return Int.max }
        let (bytes, byteOverflow) = pixels.multipliedReportingOverflow(by: 4)
        return byteOverflow ? Int.max : max(bytes, 1)
    }
}

extension PassivePreviewRendering {
    func render(
        _ url: URL,
        itemIndex: Int,
        maxPixelSize: Int,
        priority: TaskPriority = Task.currentPriority
    ) async throws -> PassivePreviewArtifact {
        try await render(PassivePreviewRequest(
            url: url,
            itemIndex: itemIndex,
            maxPixelSize: maxPixelSize,
            priority: priority
        ))
    }
}
