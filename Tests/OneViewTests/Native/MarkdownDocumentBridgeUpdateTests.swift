import Foundation
@testable import OneView
import Testing

struct TextDocumentBridgeTests {
    @Test func sendsExactSourceAsStructuredData() throws {
        let source = String(repeating: "large </script> document 📄\n", count: 20000)
        let document = try TextDocumentBridgeDocument(
            documentID: "document-id",
            revision: 7,
            source: source,
            presentationProfile: .source(.typescript),
            documentBaseURL: URL(fileURLWithPath: "/tmp"),
            resourceBaseURL: #require(
                URL(string: "oneview-document://resource/document-id/")
            ),
            isEditable: true
        )

        #expect(TextDocumentBridge.protocolVersion == 9)
        let preparation = try #require(document.arguments(for: "prepareDocument")["payload"] as? [String: Any])
        #expect(preparation["source"] as? String == source)
        for operation in ["installPreparedDocument", "acknowledgeCommit", "rollbackCommit", "finalizeCommit"] {
            let arguments = document.arguments(for: operation)
            #expect(arguments["payload"] == nil)
            #expect(arguments["revision"] as? Int == document.revision)
        }
        #expect(!TextDocumentBridge.operationScript.contains(source))
        #expect(document.bridgePayload["source"] as? String == source)
        #expect(document.bridgePayload["documentID"] as? String == "document-id")
        #expect(document.bridgePayload["isEditable"] as? Bool == true)
        let profile = try #require(
            document.bridgePayload["presentationProfile"] as? [String: String]
        )
        #expect(profile["kind"] == "source")
        #expect(profile["language"] == "typescript")
        #expect(profile["wrapsLines"] == "false")
    }

    @Test func operationScriptExposesOnlyTheAtomicTransaction() {
        let script = TextDocumentBridge.operationScript
        #expect(script.contains("prepareDocument"))
        #expect(script.contains("const requestedOperation = operation"))
        #expect(!script.contains("const operation"))
        #expect(script.contains("await method(payload)"))
        #expect(script.contains("await method(revision)"))
        #expect(script.contains("errorCode"))
        #expect(!script.contains("bridge.update"))
    }

    @Test func rendererShellCarriesStableFailureAndLocalizedAccessibilityContracts() throws {
        let shell = try TextDocumentHTML.shell()

        #expect(shell.contains("runtime_initialization_failed"))
        #expect(!shell.contains("{{ONEVIEW_DOCUMENT_LABEL}}"))
        #expect(shell.contains(OneViewL10n.string("text.document")))
        #expect(!shell.contains("Не удалось запустить редактор"))
    }
}
