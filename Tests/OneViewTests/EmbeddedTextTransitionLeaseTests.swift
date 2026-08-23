import Foundation
@testable import OneView
import Testing

struct EmbeddedTextTransitionLeaseTests {
    @MainActor
    @Test func visibleDocumentStaysFrozenUntilReplacementOutcomeIsKnown() {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-embedded-transition-\(UUID().uuidString).txt")
        let document = EditableTextDocument(
            url: url,
            format: .source(.plain),
            source: "original"
        )
        let lease = EmbeddedTextTransitionLease()

        #expect(lease.acquire(document))
        #expect(lease.document === document)
        #expect(!document.acceptsEdits)
        #expect(!document.replaceSource("late edit"))

        #expect(lease.release(visibleDocument: document) === document)
        #expect(lease.document == nil)
        #expect(document.acceptsEdits)
        #expect(document.replaceSource("edit after recovery"))
    }
}
