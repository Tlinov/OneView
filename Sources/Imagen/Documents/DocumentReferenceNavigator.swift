import AppKit
import Foundation
import WebKit

@MainActor
final class DocumentReferenceNavigator {
    private let perform: @MainActor (DocumentLinkAction) -> Void

    init(
        perform: @escaping @MainActor (DocumentLinkAction) -> Void = performDefaultDocumentLinkAction
    ) {
        self.perform = perform
    }

    func activate(_ url: URL, documentRoot: URL?) {
        if let action = DocumentLinkPolicy.action(for: url, documentRoot: documentRoot) {
            perform(action)
        }
    }

    func activate(_ navigation: WKNavigationAction, documentRoot: URL?) {
        guard navigation.navigationType == .linkActivated,
              !navigation.modifierFlags.contains(.command),
              let url = navigation.request.url
        else { return }
        activate(url, documentRoot: documentRoot)
    }

    func activate(
        _ message: [String: Any],
        expectedDocumentID: String,
        documentRoot: URL?
    ) {
        guard message["documentID"] as? String == expectedDocumentID,
              let reference = message["reference"] as? [String: String],
              let kind = reference["kind"],
              let value = reference["value"]
        else { return }

        let action: DocumentLinkAction? = switch kind {
        case "url":
            URL(string: value).flatMap {
                DocumentLinkPolicy.action(for: $0, documentRoot: documentRoot)
            }
        case "path":
            DocumentLinkPolicy.action(forPath: value, relativeTo: documentRoot)
        default:
            nil
        }
        if let action { perform(action) }
    }
}

@MainActor
private func performDefaultDocumentLinkAction(_ action: DocumentLinkAction) {
    switch action {
    case let .openExternal(url):
        NSWorkspace.shared.open(url)
    case let .revealInFinder(url):
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}
