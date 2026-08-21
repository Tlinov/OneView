import SwiftUI
import WebKit

struct TextDocumentPreview: NSViewRepresentable {
    let source: String
    let sourceRevision: Int
    let presentationProfile: TextDocumentPresentationProfile
    let documentURL: URL
    let viewportMemory: TextDocumentViewportMemory
    let finder: TextDocumentFinder
    let isEditable: Bool
    let command: ViewerControls.Event?
    let windowScaler: TextDocumentWindowScaler
    let horizontalNavigationEnabled: Bool
    let canNavigateHorizontally: (NavigationDirection) -> Bool
    let navigateHorizontally: (NavigationDirection) -> Void
    let replaceSource: (String) -> Bool

    init(
        source: String,
        sourceRevision: Int = -1,
        presentationProfile: TextDocumentPresentationProfile,
        documentURL: URL,
        viewportMemory: TextDocumentViewportMemory = TextDocumentViewportMemory(),
        finder: TextDocumentFinder = TextDocumentFinder(),
        isEditable: Bool,
        command: ViewerControls.Event? = nil,
        windowScaler: TextDocumentWindowScaler = .inert,
        horizontalNavigationEnabled: Bool = true,
        canNavigateHorizontally: @escaping (NavigationDirection) -> Bool = { _ in true },
        navigateHorizontally: @escaping (NavigationDirection) -> Void = { _ in },
        replaceSource: @escaping (String) -> Bool
    ) {
        self.source = source
        self.sourceRevision = sourceRevision
        self.presentationProfile = presentationProfile
        self.documentURL = documentURL
        self.viewportMemory = viewportMemory
        self.finder = finder
        self.isEditable = isEditable
        self.command = command
        self.windowScaler = windowScaler
        self.horizontalNavigationEnabled = horizontalNavigationEnabled
        self.canNavigateHorizontally = canNavigateHorizontally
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
            context.coordinator.assetSchemeHandler,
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
        let view = TextDocumentWebView(frame: .zero, configuration: configuration)
        view.textFinder = finder
        finder.attach(to: view)
        view.seedZoomCommand(command?.id)
        view.navigationDelegate = context.coordinator
        view.allowsMagnification = true
        view.setValue(false, forKey: "drawsBackground")
        view.windowScaler = windowScaler
        view.updateRepresentation(
            documentURL: documentURL,
            horizontalNavigationEnabled: horizontalNavigationEnabled,
            canNavigateHorizontally: canNavigateHorizontally,
            navigateHorizontally: navigateHorizontally
        )
        return view
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        guard let webView = webView as? TextDocumentWebView else { return }
        if webView.textFinder !== finder {
            webView.textFinder?.detach(from: webView)
            webView.textFinder = finder
        }
        finder.attach(to: webView)
        webView.updateRepresentation(
            documentURL: documentURL,
            horizontalNavigationEnabled: horizontalNavigationEnabled,
            canNavigateHorizontally: canNavigateHorizontally,
            navigateHorizontally: navigateHorizontally
        )
        webView.windowScaler = windowScaler
        webView.consume(command)
        context.coordinator.replaceSource = replaceSource
        context.coordinator.update(
            webView,
            source: source,
            sourceRevision: sourceRevision,
            presentationProfile: presentationProfile,
            documentURL: documentURL,
            isEditable: isEditable
        )
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        if let webView = webView as? TextDocumentWebView {
            webView.textFinder?.detach(from: webView)
            webView.textFinder = nil
        }
        coordinator.captureViewport(in: webView)
        webView.configuration.userContentController.removeScriptMessageHandler(
            forName: Coordinator.messageHandlerName
        )
        if webView.navigationDelegate === coordinator {
            webView.navigationDelegate = nil
        }
        coordinator.releaseDocumentResources()
    }

    typealias Coordinator = TextDocumentPreviewCoordinator
}
