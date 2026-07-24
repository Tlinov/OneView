import SwiftUI
import WebKit

struct MarkdownDocumentPreview: NSViewRepresentable {
    let source: String
    let sourceRevision: Int
    let editingProfile: MarkdownDocumentEditingProfile
    let documentURL: URL
    let viewportMemory: MarkdownDocumentViewportMemory
    let isEditable: Bool
    let command: ViewerControls.Event?
    let scaleWindow: TextDocumentWindowScaleHandler
    let navigateHorizontally: (NavigationDirection) -> Void
    let replaceSource: (String) -> Bool

    init(
        source: String,
        sourceRevision: Int = -1,
        editingProfile: MarkdownDocumentEditingProfile,
        documentURL: URL,
        viewportMemory: MarkdownDocumentViewportMemory = MarkdownDocumentViewportMemory(),
        isEditable: Bool,
        command: ViewerControls.Event? = nil,
        scaleWindow: @escaping TextDocumentWindowScaleHandler = { _ in nil },
        navigateHorizontally: @escaping (NavigationDirection) -> Void = { _ in },
        replaceSource: @escaping (String) -> Bool
    ) {
        self.source = source
        self.sourceRevision = sourceRevision
        self.editingProfile = editingProfile
        self.documentURL = documentURL
        self.viewportMemory = viewportMemory
        self.isEditable = isEditable
        self.command = command
        self.scaleWindow = scaleWindow
        self.navigateHorizontally = navigateHorizontally
        self.replaceSource = replaceSource
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(replaceSource: replaceSource, viewportMemory: viewportMemory)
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
        let view = NavigationAwareMarkdownWebView(frame: .zero, configuration: configuration)
        view.seedZoomCommand(command?.id)
        view.navigationDelegate = context.coordinator
        view.allowsMagnification = true
        view.setValue(false, forKey: "drawsBackground")
        view.scaleWindow = scaleWindow
        view.updateRepresentation(
            documentURL: documentURL,
            navigateHorizontally: navigateHorizontally
        )
        return view
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        guard let webView = webView as? NavigationAwareMarkdownWebView else { return }
        webView.updateRepresentation(
            documentURL: documentURL,
            navigateHorizontally: navigateHorizontally
        )
        webView.scaleWindow = scaleWindow
        webView.consume(command)
        context.coordinator.replaceSource = replaceSource
        context.coordinator.update(
            webView,
            source: source,
            sourceRevision: sourceRevision,
            editingProfile: editingProfile,
            documentURL: documentURL,
            isEditable: isEditable
        )
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.captureViewport(in: webView)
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
