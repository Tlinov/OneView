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
            try Task.checkCancellation()
            _ = try StableFileContentReader.regularFileSize(url)
            return .systemPreview(SystemPreviewSource(
                sourceGeometry: SystemPreviewSource.defaultGeometry,
                sourceFingerprint: FileContentFingerprint.make(for: url)
            ))
        }
    }
}
