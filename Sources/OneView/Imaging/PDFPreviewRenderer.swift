import Foundation

struct PDFPreviewRenderer: PassivePreviewRendering {
    private let store: PDFDocumentStore
    private let outputMemoryPolicy: PassivePreviewOutputMemoryPolicy

    init(
        store: PDFDocumentStore = .shared,
        outputMemoryPolicy: PassivePreviewOutputMemoryPolicy = .init()
    ) {
        self.store = store
        self.outputMemoryPolicy = outputMemoryPolicy
    }

    func render(_ request: PassivePreviewRequest) async throws -> PassivePreviewArtifact {
        try await store.render(
            request,
            outputWorkingBytes: outputMemoryPolicy.workingBytes(
                maximumPixelDimension: request.maxPixelSize
            )
        )
    }
}
