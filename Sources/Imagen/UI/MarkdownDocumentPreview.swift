import SwiftUI
import WebKit

struct MarkdownDocumentPreview: NSViewRepresentable {
    let source: String
    let editingProfile: MarkdownDocumentEditingProfile
    let documentURL: URL
    let isEditable: Bool
    let replaceSource: (String) -> Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(replaceSource: replaceSource)
    }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.setURLSchemeHandler(
            DocumentRendererAssetSchemeHandler(),
            forURLScheme: DocumentRendererAssetSchemeHandler.scheme
        )
        configuration.setURLSchemeHandler(
            context.coordinator.resourceSchemeHandler,
            forURLScheme: DocumentResourceSchemeHandler.scheme
        )
        configuration.userContentController.add(
            context.coordinator,
            name: Coordinator.messageHandlerName
        )
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.allowsMagnification = true
        view.setValue(false, forKey: "drawsBackground")
        return view
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.replaceSource = replaceSource
        context.coordinator.update(
            webView,
            source: source,
            editingProfile: editingProfile,
            documentURL: documentURL,
            isEditable: isEditable
        )
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeScriptMessageHandler(
            forName: Coordinator.messageHandlerName
        )
        if webView.navigationDelegate === coordinator {
            webView.navigationDelegate = nil
        }
        coordinator.releaseDocumentResources()
    }

    typealias Coordinator = MarkdownDocumentPreviewCoordinator
}
