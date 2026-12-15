import Foundation
@testable import OneView
import Testing

struct PresentationSourceAdmissionPolicyTests {
    @Test func familyLimitsAndWorkingSetEstimatesAreExplicit() throws {
        let policy = PresentationSourceAdmissionPolicy(maximumSVGBytes: 10, maximumTextBytes: 20)

        #expect(try policy.admit(fileBytes: 10, family: .svg) == .init(
            fileBytes: 10,
            estimatedWorkingBytes: 80
        ))
        #expect(try policy.admit(fileBytes: 20, family: .text) == .init(
            fileBytes: 20,
            estimatedWorkingBytes: 120
        ))
        #expect(throws: PresentationPreparationError.resourceLimitExceeded(
            actualBytes: 11,
            maximumBytes: 10
        )) {
            _ = try policy.admit(fileBytes: 11, family: .svg)
        }
        #expect(throws: PresentationPreparationError.resourceLimitExceeded(
            actualBytes: 21,
            maximumBytes: 20
        )) {
            _ = try policy.admit(fileBytes: 21, family: .text)
        }
    }

    @Test func oversizedTextIsRejectedBeforeTheReaderRuns() async throws {
        let url = temporaryURL(extension: "txt")
        try Data(repeating: 0x61, count: 6).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let reader = SourceAdmissionReaderProbe()
        let policy = PresentationSourceAdmissionPolicy(maximumSVGBytes: 100, maximumTextBytes: 5)

        await #expect(throws: PresentationPreparationError.resourceLimitExceeded(
            actualBytes: 6,
            maximumBytes: 5
        )) {
            _ = try await TextDocumentLoader.loadDocument(
                url,
                readSource: reader.read,
                admissionPolicy: policy,
                memoryBudget: makeBudget()
            )
        }

        #expect(await reader.readCount == 0)
    }

    @Test func oversizedSVGIsRejectedBeforeXMLParsing() throws {
        let url = temporaryURL(extension: "svg")
        try Data(repeating: 0x20, count: 6).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let policy = PresentationSourceAdmissionPolicy(maximumSVGBytes: 5, maximumTextBytes: 100)

        #expect(throws: PresentationPreparationError.resourceLimitExceeded(
            actualBytes: 6,
            maximumBytes: 5
        )) {
            _ = try SVGPreparedSourceLoader.loadSynchronously(url, admissionPolicy: policy)
        }
    }

    @Test func successfulTextLoadReleasesItsTransientReservation() async throws {
        let url = temporaryURL(extension: "txt")
        try Data("prepared".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let budget = makeBudget()

        let loaded = try await TextDocumentLoader.loadDocument(
            url,
            admissionPolicy: .init(maximumSVGBytes: 100, maximumTextBytes: 100),
            memoryBudget: budget
        )

        #expect(loaded.source == "prepared")
        #expect(await budget.snapshot().reservedBytes == 0)
        #expect(await budget.snapshot().reservations == 0)
    }

    @Test func textReadReAdmitsBothGrowthAndShrinkBeforeItsSecondAttempt() async throws {
        try await assertTextRetry(initial: "small", replacement: "a larger text source")
        try await assertTextRetry(initial: "a larger text source", replacement: "small")
    }

    @Test func aSecondIdentityChangeEndsPreparationAndReleasesMemory() async throws {
        let url = temporaryURL(extension: "txt")
        try Data("source".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let reader = AlwaysChangingSourceReader()
        let budget = makeBudget()

        await #expect(throws: PresentationPreparationError.sourceChangedDuringPreparation) {
            _ = try await TextDocumentLoader.loadDocument(
                url,
                readSource: { url, expectedBytes, maximumBytes in
                    await reader.read(
                        url,
                        expectedBytes: expectedBytes,
                        maximumBytes: maximumBytes
                    )
                },
                admissionPolicy: .init(maximumSVGBytes: 100, maximumTextBytes: 100),
                memoryBudget: budget
            )
        }

        #expect(await reader.attempts == 2)
        #expect(await budget.snapshot().reservedBytes == 0)
    }

    private func assertTextRetry(initial: String, replacement: String) async throws {
        let url = temporaryURL(extension: "txt")
        try Data(initial.utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let reader = ResizingTextSourceReader(replacement: Data(replacement.utf8))
        let budget = makeBudget()

        let loaded = try await TextDocumentLoader.loadDocument(
            url,
            readSource: { url, expectedBytes, maximumBytes in
                try await reader.read(
                    url,
                    expectedBytes: expectedBytes,
                    maximumBytes: maximumBytes
                )
            },
            admissionPolicy: .init(maximumSVGBytes: 100, maximumTextBytes: 100),
            memoryBudget: budget
        )

        #expect(loaded.source == replacement)
        #expect(await reader.expectedSizes == [initial.utf8.count, replacement.utf8.count])
        #expect(await budget.snapshot().reservedBytes == 0)
    }

    private func temporaryURL(extension pathExtension: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-source-admission-\(UUID().uuidString)")
            .appendingPathExtension(pathExtension)
    }

    private func makeBudget() -> PresentationMemoryBudget {
        PresentationMemoryBudget(maximumRetainedBytes: 1024, maximumTransientBytes: 1024)
    }
}

private actor SourceAdmissionReaderProbe {
    private(set) var readCount = 0

    func read(
        _ url: URL,
        _: Int,
        _: Int
    ) async throws -> StableFileContentRead {
        readCount += 1
        return try .snapshot(StableFileContentSnapshot(
            url: url,
            data: Data(contentsOf: url),
            fingerprint: FileContentFingerprint.make(for: url)
        ))
    }
}

private actor ResizingTextSourceReader {
    private let replacement: Data
    private var attempt = 0
    private(set) var expectedSizes: [Int] = []

    init(replacement: Data) {
        self.replacement = replacement
    }

    func read(
        _ url: URL,
        expectedBytes: Int,
        maximumBytes: Int
    ) throws -> StableFileContentRead {
        expectedSizes.append(expectedBytes)
        attempt += 1
        if attempt == 1 {
            try replacement.write(to: url, options: .atomic)
            return .changed
        }
        return try StableFileContentReader.readAttempt(
            url,
            expectedBytes: expectedBytes,
            maximumBytes: maximumBytes
        )
    }
}

private actor AlwaysChangingSourceReader {
    private(set) var attempts = 0

    func read(
        _: URL,
        expectedBytes _: Int,
        maximumBytes _: Int
    ) -> StableFileContentRead {
        attempts += 1
        return .changed
    }
}
