import Foundation

extension PresentationSourceRepository {
    static func prepare(
        _ url: URL,
        plan: PresentationPlan,
        priority: TaskPriority,
        dependencies: PreparationDependencies
    ) async throws -> SourceArtifact {
        switch plan {
        case .raster:
            throw PresentationPreparationError.unsupported
        case .pdf:
            return try await .pdf(PDFWarmMetadata.load(
                url,
                priority: priority,
                memoryBudget: dependencies.resourceBudget
            ))
        case .svg:
            return try await .svg(SVGPreparedSourceLoader.load(
                url,
                priority: priority,
                memoryBudget: dependencies.resourceBudget
            ))
        case .video:
            return try await .video(dependencies.videoSourceLoader(url, priority))
        case .text:
            return try await .text(dependencies.textDocumentLoader(url))
        case .systemPreview:
            return try await dependencies.resourceBudget.withReservation(
                cost: systemPreviewPixelSize * systemPreviewPixelSize * 4,
                priority: .init(taskPriority: priority)
            ) {
                let sourceFingerprint = FileContentFingerprint.make(for: url)
                let preview = try await dependencies.systemPreviewRenderer.render(
                    url,
                    itemIndex: 0,
                    maxPixelSize: systemPreviewPixelSize,
                    priority: priority
                )
                guard sourceFingerprint == FileContentFingerprint.make(for: url) else {
                    throw PresentationPreparationError.sourceChangedDuringPreparation
                }
                return .systemPreview(SystemPreviewSource(
                    sourceGeometry: preview.sourceGeometry,
                    sourceFingerprint: sourceFingerprint
                ))
            }
        }
    }
}
