import Foundation

extension TextDocumentLoader {
    static func load(
        _ url: URL,
        readSource: @escaping SourceReader = StableSourcePreparation.readSource,
        decodeSource: @escaping SourceDecoder = Self.decode,
        admissionPolicy: PresentationSourceAdmissionPolicy = .standard,
        memoryBudget: PresentationMemoryBudget = .shared,
        workPriority: PresentationMemoryBudget.WorkPriority? = nil
    ) async throws -> (TextDocumentFormat, String) {
        try Task.checkCancellation()
        guard let format = TextDocumentFormat.detect(url) else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
        let taskPriority = Task.currentPriority
        let source = try await StableSourcePreparation.prepare(
            .init(
                url: url,
                family: .text,
                admissionPolicy: admissionPolicy,
                memoryBudget: memoryBudget,
                priority: taskPriority,
                workPriority: workPriority
            ),
            readSource: readSource
        ) { snapshot in
            try decodeSource(snapshot.data)
        }
        return (format, source)
    }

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
            guard let format = TextDocumentFormat.detect(url) else {
                throw CocoaError(.fileReadUnsupportedScheme)
            }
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
                return LoadedDocument(
                    format: format,
                    source: decoded.source,
                    fileSnapshot: FileSnapshot(
                        encoding: decoded.encoding,
                        fingerprint: snapshot.fingerprint
                    )
                )
            }
        }
    }

    private static func decode(_ data: Data) throws -> String {
        try decodedText(from: data).source
    }
}
