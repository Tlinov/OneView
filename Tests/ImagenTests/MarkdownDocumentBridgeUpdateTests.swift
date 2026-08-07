import Foundation
@testable import Imagen
import Testing

struct TextDocumentBridgeUpdateTests {
    @Test func sendsExactSourceAndStableProfileAsStructuredData() throws {
        let source = String(repeating: "large </script> document 📄\n", count: 20000)
        let update = try TextDocumentBridgeUpdate(
            documentID: "document-id",
            revision: 7,
            source: source,
            presentationProfile: .source(.typescript),
            documentBaseURL: URL(fileURLWithPath: "/tmp"),
            resourceBaseURL: #require(URL(string: "imagen-document://resource/document-id/"))
        )

        #expect(TextDocumentBridgeUpdate.protocolVersion == 4)
        #expect(!TextDocumentBridgeUpdate.invocationScript.contains(source))
        #expect(update.bridgePayload["source"] as? String == source)
        #expect(update.bridgePayload["documentID"] as? String == "document-id")
        let profile = try #require(update.bridgePayload["presentationProfile"] as? [String: String])
        #expect(profile["kind"] == "source")
        #expect(profile["language"] == "typescript")
        #expect(profile["wrapsLines"] == "false")
        #expect(TextDocumentBridgeUpdate.invocationScript.contains("await bridge.update(payload)"))
    }
}
