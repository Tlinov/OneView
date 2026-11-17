import Foundation

extension TextDocumentLoader {
    static func loadDocument(
        _ url: URL,
        priority: TaskPriority = Task.currentPriority,
        readSource: @escaping SourceReader = StableSourcePreparation.readSource,
        decodeText: @escaping @Sendable (Data) throws -> DecodedText = Self.decodedText,
        admissionPolicy: PresentationSourceAdmissionPolicy = .standard,
        memoryBudget: PresentationMemoryBudget = .shared,
        workPriority: PresentationMemoryBudget.WorkPriority? = nil
    ) async throws -> LoadedDocument {
        try await PresentationInstrumentation.measure("PrepareSource") {
            try Task.checkCancellation()
            let declared = TextDocumentFormat.detect(url)
            let format = declared ?? .source(.plain)
            return try await StableSourcePreparation.prepare(
                .init(
                    url: url,
                    family: .text,
                    admissionPolicy: admissionPolicy,
                    memoryBudget: memoryBudget,
                    priority: priority,
                    workPriority: workPriority
                ),
                readSource: readSource
            ) { snapshot in
                let decoded = try decodeText(snapshot.data)
                if declared == nil, !isReadableProse(decoded.source) {
                    throw CocoaError(.fileReadInapplicableStringEncoding)
                }
                return LoadedDocument(
                    format: format,
                    source: decoded.source,
                    fileSnapshot: FileSnapshot(
                        encoding: decoded.encoding,
                        snapshot: snapshot
                    )
                )
            }
        }
    }
}
