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
