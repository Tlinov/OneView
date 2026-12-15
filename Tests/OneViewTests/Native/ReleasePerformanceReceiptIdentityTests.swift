import Foundation
@testable import OneView
import Testing

struct ReleasePerformanceReceiptIdentityTests {
    @Test func identityPinsBudgetCorpusAndCurrentSource() throws {
        let corpusHash = BenchmarkCorpusIdentity.hash(["b:2", "a:1"])
        let identity = try ReleasePerformanceReceiptIdentity.current(corpusHash: corpusHash)

        try identity.validate()
        #expect(identity.budgetSchemaVersion == 1)
        #expect(identity.budgetHash == ReleasePerformanceBudgets.shared.contentHash)
        #expect(identity.corpusHash == BenchmarkCorpusIdentity.hash(["a:1", "b:2"]))
        #expect(BenchmarkSourceRevision.isRevision(identity.commit))
    }

    @Test func identityRejectsAReceiptFromAnotherBudget() {
        let identity = ReleasePerformanceReceiptIdentity(
            budgetSchemaVersion: 1,
            budgetHash: String(repeating: "0", count: 64),
            corpusHash: String(repeating: "1", count: 64),
            commit: String(repeating: "2", count: 40)
        )

        #expect(throws: ReleasePerformanceReceiptIdentityError.budgetMismatch) {
            try identity.validate()
        }
    }

    @Test func identityRejectsAWellFormedReceiptFromAnotherCommit() throws {
        let current = try ReleasePerformanceReceiptIdentity.current(
            corpusHash: BenchmarkCorpusIdentity.hash(["fixture"])
        )
        let differentCommit = current.commit.first == "0"
            ? String(repeating: "1", count: current.commit.count)
            : String(repeating: "0", count: current.commit.count)
        let stale = ReleasePerformanceReceiptIdentity(
            budgetSchemaVersion: current.budgetSchemaVersion,
            budgetHash: current.budgetHash,
            corpusHash: current.corpusHash,
            commit: differentCommit
        )

        #expect(throws: ReleasePerformanceReceiptIdentityError.commitMismatch(
            expected: current.commit,
            actual: differentCommit
        )) {
            try stale.validate()
        }
    }

    @Test func corpusFramingDistinguishesEmbeddedSeparatorsFromSeparateItems() {
        #expect(BenchmarkCorpusIdentity.hash(["a\nb"]) != BenchmarkCorpusIdentity.hash(["a", "b"]))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ONEVIEW_RELEASE_EVIDENCE_VERIFY"] == "1"))
    func familyVerifiersAcceptPackagedReceipts() throws {
        let environment = ProcessInfo.processInfo.environment
        let evidencePath = try #require(environment["ONEVIEW_RELEASE_EVIDENCE_DIRECTORY"])
        let expectedCommit = try #require(environment["ONEVIEW_RELEASE_EVIDENCE_COMMIT"])
        let evidence = URL(fileURLWithPath: evidencePath, isDirectory: true)
        let receipts = evidence.appendingPathComponent("Receipts", isDirectory: true)

        let raster: BenchmarkReceipt = try decodeReleaseReceipt("raster", from: receipts)
        try raster.validate()
        let diagram: DiagramBenchmarkReceipt = try decodeReleaseReceipt("diagram", from: receipts)
        try diagram.validate()
        let text: TextDocumentBenchmarkReceipt = try decodeReleaseReceipt("text", from: receipts)
        try text.validate()
        let native: NativePresentationBenchmarkReceipt = try decodeReleaseReceipt(
            "native",
            from: receipts
        )
        try native.validate()
        let pdfReading: PDFReadingBenchmarkReceipt = try decodeReleaseReceipt("pdfReading", from: receipts)
        try pdfReading.validate()
        let parity: PresentationParityReceipt = try decodeReleaseReceipt("parity", from: receipts)
        try parity.validate()
        let fidelity: PresentationFidelityReceipt = try decodeReleaseReceipt(
            "fidelity",
            from: receipts
        )
        let fidelityRoot = evidence
            .appendingPathComponent("Inputs", isDirectory: true)
            .appendingPathComponent("PresentationFidelity", isDirectory: true)
        let fidelityFixtures = fidelityRoot
            .appendingPathComponent("Tests", isDirectory: true)
            .appendingPathComponent("OneViewTests", isDirectory: true)
            .appendingPathComponent("Fixtures", isDirectory: true)
        let fidelityCorpus = try PresentationFidelityCorpus.load(
            from: fidelityRoot
                .appendingPathComponent("Benchmarks", isDirectory: true)
                .appendingPathComponent("PresentationFidelityCorpus.json"),
            fixtureURL: { name in
                let url = fidelityFixtures.appendingPathComponent(name)
                return FileManager.default.isReadableFile(atPath: url.path) ? url : nil
            }
        )
        try fidelity.validate(corpus: fidelityCorpus)

        let sourceCommits = [
            raster.identity.commit,
            diagram.identity.commit,
            text.identity.commit,
            native.identity.commit,
            pdfReading.identity.commit,
            parity.identity.commit,
            fidelity.identity.commit,
        ]
        #expect(sourceCommits.allSatisfy { $0 == expectedCommit.lowercased() })
    }
}

private func decodeReleaseReceipt<Value: Decodable>(
    _ family: String,
    from directory: URL
) throws -> Value {
    try JSONDecoder().decode(
        Value.self,
        from: Data(
            contentsOf: directory.appendingPathComponent("\(family).json"),
            options: .mappedIfSafe
        )
    )
}
