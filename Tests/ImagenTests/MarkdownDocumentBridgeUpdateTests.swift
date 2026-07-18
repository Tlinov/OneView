import Foundation
@testable import Imagen
import Testing

struct MarkdownDocumentBridgeUpdateTests {
    @Test func sendsDocumentSourceAsStructuredDataInsteadOfCompilingItAsJavaScript() throws {
        let source = String(repeating: "large </script> document 📄\n", count: 20000)
        let update = try MarkdownDocumentBridgeUpdate(
            documentID: "document-id",
            revision: 7,
            source: source,
            editingProfile: .markdown,
            documentBaseURL: URL(fileURLWithPath: "/tmp/"),
            resourceBaseURL: #require(URL(string: "imagen-document://resource/document-id/"))
        )

        #expect(MarkdownDocumentBridgeUpdate.invocationScript.utf8.count < 1500)
        #expect(!MarkdownDocumentBridgeUpdate.invocationScript.contains(source))
        #expect(update.bridgePayload["source"] as? String == source)
        #expect(update.bridgePayload["revision"] as? Int == 7)
    }

    @Test func retriesOnlyTheLatestUncompletedRevisionInTheCurrentShell() throws {
        let update = try makeUpdate(documentID: "current", revision: 7)

        #expect(update.shouldRetryEvaluation(
            currentDocumentID: "current",
            revisionHighWatermark: 7,
            lastCompletedRevision: 6,
            hasLoadedShell: true,
            hasPendingUpdate: false
        ))
        #expect(!update.shouldRetryEvaluation(
            currentDocumentID: "current",
            revisionHighWatermark: 8,
            lastCompletedRevision: 6,
            hasLoadedShell: true,
            hasPendingUpdate: false
        ))
        #expect(!update.shouldRetryEvaluation(
            currentDocumentID: "current",
            revisionHighWatermark: 7,
            lastCompletedRevision: 7,
            hasLoadedShell: true,
            hasPendingUpdate: false
        ))
    }

    @Test func processResetRejectsTheOldEvaluationAndAdmitsOnlyItsReplacement() throws {
        let obsolete = try makeUpdate(documentID: "current", revision: 7)
        let replacement = try makeUpdate(documentID: "current", revision: 8)

        #expect(!obsolete.shouldRetryEvaluation(
            currentDocumentID: "current",
            revisionHighWatermark: 8,
            lastCompletedRevision: 0,
            hasLoadedShell: true,
            hasPendingUpdate: false
        ))
        #expect(replacement.shouldRetryEvaluation(
            currentDocumentID: "current",
            revisionHighWatermark: 8,
            lastCompletedRevision: 0,
            hasLoadedShell: true,
            hasPendingUpdate: false
        ))
        #expect(!replacement.shouldRetryEvaluation(
            currentDocumentID: "current",
            revisionHighWatermark: 8,
            lastCompletedRevision: 0,
            hasLoadedShell: false,
            hasPendingUpdate: false
        ))
    }

    private func makeUpdate(documentID: String, revision: Int) throws -> MarkdownDocumentBridgeUpdate {
        try MarkdownDocumentBridgeUpdate(
            documentID: documentID,
            revision: revision,
            source: "# Revision \(revision)",
            editingProfile: .markdown,
            documentBaseURL: URL(fileURLWithPath: "/tmp/"),
            resourceBaseURL: #require(URL(string: "imagen-document://resource/\(documentID)/"))
        )
    }
}
