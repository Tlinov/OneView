import AppKit
import Foundation
import WebKit

@MainActor
package protocol ExternalReferenceWorkspace {
    func defaultApplicationURL(for referenceURL: URL) -> URL?
    func applicationURLs(for referenceURL: URL) -> [URL]
    func openReference(_ referenceURL: URL)
    func openReference(_ referenceURL: URL, withApplicationAt applicationURL: URL)
    func revealReference(_ referenceURL: URL)
}

extension NSWorkspace: ExternalReferenceWorkspace {
    package func defaultApplicationURL(for referenceURL: URL) -> URL? {
        urlForApplication(toOpen: referenceURL)
    }

    package func applicationURLs(for referenceURL: URL) -> [URL] {
        urlsForApplications(toOpen: referenceURL)
    }

    package func openReference(_ referenceURL: URL) {
        open(referenceURL)
    }

    package func openReference(_ referenceURL: URL, withApplicationAt applicationURL: URL) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        open(
            [referenceURL],
            withApplicationAt: applicationURL,
            configuration: configuration,
            completionHandler: nil
        )
    }

    package func revealReference(_ referenceURL: URL) {
        activateFileViewerSelecting([referenceURL])
    }
}

@MainActor
final class DocumentReferenceNavigator {
    private let perform: @MainActor (DocumentLinkAction) -> Void

    init(
        workspace: any ExternalReferenceWorkspace = NSWorkspace.shared
    ) {
        perform = { action in
            switch action {
            case let .openExternal(url):
                Self.openExternally(url, workspace: workspace)
            case let .revealInFinder(url):
                workspace.revealReference(url)
            }
        }
    }

    init(perform: @escaping @MainActor (DocumentLinkAction) -> Void) {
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

    private static func openExternally(
        _ url: URL,
        workspace: any ExternalReferenceWorkspace
    ) {
        guard let defaultApplication = workspace.defaultApplicationURL(for: url),
              isOneView(defaultApplication)
        else {
            workspace.openReference(url)
            return
        }

        guard let externalApplication = workspace.applicationURLs(for: url)
            .first(where: { !isOneView($0) })
        else { return }

        workspace.openReference(url, withApplicationAt: externalApplication)
    }

    private static func isOneView(_ applicationURL: URL) -> Bool {
        Bundle(url: applicationURL)?.bundleIdentifier == OneViewApplicationIdentity.bundleIdentifier
    }
}
