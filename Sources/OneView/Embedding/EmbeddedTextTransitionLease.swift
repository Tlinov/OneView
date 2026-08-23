import Foundation

/// Owns edit admission for the exact text document that remains visible while
/// an embedded replacement is prepared. The lease ends only after the session
/// knows whether that document was retired or restored.
@MainActor
final class EmbeddedTextTransitionLease {
    private(set) var document: EditableTextDocument?

    @discardableResult
    func acquire(_ document: EditableTextDocument) -> Bool {
        if self.document === document { return true }
        guard self.document == nil, document.freezeForTransition() else { return false }
        self.document = document
        return true
    }

    @discardableResult
    func release(
        visibleDocument: EditableTextDocument?
    ) -> EditableTextDocument? {
        guard let document else { return nil }
        self.document = nil
        guard document === visibleDocument else { return nil }
        document.resumeEditingAfterTransition()
        return document
    }
}
