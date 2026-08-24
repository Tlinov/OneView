import Foundation

/// Produces one bounded, source-identified Quick Look frame that can cover the
/// live QLPreviewView until its compositor surface is ready.
struct SystemPreviewSourceLoader {
    private let renderer: any PassivePreviewRendering

    init(renderer: any PassivePreviewRendering = QuickLookPreviewRenderer(
        responseTimeout: .seconds(2)
    )) {
        self.renderer = renderer
    }

    func load(
        _ url: URL,
        priority: TaskPriority,
        memoryBudget: PresentationMemoryBudget
    ) async throws -> PresentationSourceRepository.SystemPreviewSource {
        try Task.checkCancellation()
        _ = try StableFileContentReader.regularFileSize(url)
        let expectedFingerprint = FileContentFingerprint.make(for: url)
        let pixelDimension = PresentationSourceRepository.SystemPreviewSource
            .warmFramePixelDimension
        let workingBytes = PassivePreviewOutputMemoryPolicy().workingBytes(
            maximumPixelDimension: pixelDimension
        )
        let warmFrame = try await memoryBudget.withReservation(
            cost: workingBytes,
            priority: .init(taskPriority: priority)
        ) {
            try await renderer.render(
                url,
                itemIndex: 0,
                maxPixelSize: pixelDimension,
                priority: priority
            )
        }
        try Task.checkCancellation()
        guard expectedFingerprint == FileContentFingerprint.make(for: url) else {
            throw PresentationPreparationError.sourceChangedDuringPreparation
        }
        return PresentationSourceRepository.SystemPreviewSource(
            sourceGeometry: warmFrame.sourceGeometry,
            sourceFingerprint: expectedFingerprint,
            warmFrame: warmFrame
        )
    }
}
