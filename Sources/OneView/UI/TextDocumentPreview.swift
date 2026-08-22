import SwiftUI
import WebKit

struct TextDocumentPreview: NSViewRepresentable {
    @StateObject private var surface: TextDocumentPresentationSurface
    let source: String
    let sourceRevision: Int
    let presentationSessionID: UUID?
    let presentationProfile: TextDocumentPresentationProfile
    let documentURL: URL
    let isEditable: Bool
    let command: ViewerControls.Event?
    let windowScaler: TextDocumentWindowScaler
    let horizontalNavigationEnabled: Bool
    let canNavigateHorizontally: (NavigationDirection) -> Bool
    let navigateHorizontally: (NavigationDirection) -> Void
    let replaceSource: @MainActor (String) -> Bool

    init(
        surface: TextDocumentPresentationSurface? = nil,
        source: String,
        sourceRevision: Int = -1,
        presentationSessionID: UUID? = nil,
        presentationProfile: TextDocumentPresentationProfile,
        documentURL: URL,
        viewportMemory: TextDocumentViewportMemory = TextDocumentViewportMemory(),
        isEditable: Bool,
        command: ViewerControls.Event? = nil,
        windowScaler: TextDocumentWindowScaler = .inert,
        horizontalNavigationEnabled: Bool = true,
        canNavigateHorizontally: @escaping (NavigationDirection) -> Bool = { _ in true },
        navigateHorizontally: @escaping (NavigationDirection) -> Void = { _ in },
        replaceSource: @escaping @MainActor (String) -> Bool
    ) {
        _surface = StateObject(wrappedValue: surface ?? TextDocumentPresentationSurface(
            viewportMemory: viewportMemory
        ))
        self.source = source
        self.sourceRevision = sourceRevision
        self.presentationSessionID = presentationSessionID
        self.presentationProfile = presentationProfile
        self.documentURL = documentURL
        self.isEditable = isEditable
        self.command = command
        self.windowScaler = windowScaler
        self.horizontalNavigationEnabled = horizontalNavigationEnabled
        self.canNavigateHorizontally = canNavigateHorizontally
        self.navigateHorizontally = navigateHorizontally
        self.replaceSource = replaceSource
    }

    func makeCoordinator() -> TextDocumentPresentationSurface {
        surface
    }

    func makeNSView(context: Context) -> TextDocumentWebView {
        context.coordinator.canvasView
    }

    func updateNSView(_: TextDocumentWebView, context: Context) {
        context.coordinator.update(
            TextDocumentSurfaceUpdate(
                source: source,
                sourceRevision: sourceRevision,
                presentationSessionID: presentationSessionID,
                presentationProfile: presentationProfile,
                documentURL: documentURL,
                isEditable: isEditable,
                replaceSource: replaceSource
            ),
            behavior: TextDocumentSurfaceBehavior(
                command: command,
                windowScaler: windowScaler,
                horizontalNavigationEnabled: horizontalNavigationEnabled,
                canNavigateHorizontally: canNavigateHorizontally,
                navigateHorizontally: navigateHorizontally
            )
        )
    }

    static func dismantleNSView(
        _: TextDocumentWebView,
        coordinator: TextDocumentPresentationSurface
    ) {
        coordinator.detachFromViewHierarchy()
    }
}
