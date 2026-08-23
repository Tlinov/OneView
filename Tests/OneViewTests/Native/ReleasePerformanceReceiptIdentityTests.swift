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
}
