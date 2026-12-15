import AppKit
import WebKit

@MainActor
final class TextDocumentEditingGate {
    private(set) var visibleDocumentID: String?
    private var currentDocumentID = ""
    private var documentAcceptsEdits = true
    private var bridgeIsReady = false
    private var appliedEditingState: Bool?

    var acceptsSourceChanges: Bool {
        documentAcceptsEdits && visibleDocumentID == currentDocumentID
    }

    func updateCurrent(
        documentID: String,
        acceptsEdits: Bool,
        in webView: WKWebView
    ) {
        currentDocumentID = documentID
        documentAcceptsEdits = acceptsEdits
        reconcile(in: webView)
    }

    func showCommittedDocument(_ documentID: String) {
        visibleDocumentID = documentID
    }

    func bridgeDidLoad(in webView: WKWebView) {
        bridgeIsReady = true
        appliedEditingState = nil
        reconcile(in: webView)
    }

    func reconcile(in webView: WKWebView?) {
        guard let webView else { return }
        let shouldEnable = bridgeIsReady
            && acceptsSourceChanges
        let responder = webView.window?.firstResponder as? NSView
        let editorIsFirstResponder = responder === webView || responder?.isDescendant(of: webView) == true
        if !shouldEnable, editorIsFirstResponder {
            webView.window?.makeFirstResponder(nil)
        }
        guard bridgeIsReady, appliedEditingState != shouldEnable else { return }
        appliedEditingState = shouldEnable
        webView.evaluateJavaScript(
            "window.OneViewDocumentBridge.setEditingEnabled(\(shouldEnable))",
            completionHandler: nil
        )
    }
}
