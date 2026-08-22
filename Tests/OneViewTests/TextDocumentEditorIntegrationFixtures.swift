import AppKit
import Foundation
@testable import OneView
import SwiftUI
import WebKit

struct TextDocumentChange {
    let source: String
    let profile: TextDocumentPresentationProfile
    let url: URL
}

@MainActor
final class TextRuntimeInput: ObservableObject {
    @Published var source: String
    @Published var profile: TextDocumentPresentationProfile
    @Published var url: URL

    init(source: String, profile: TextDocumentPresentationProfile, url: URL) {
        self.source = source
        self.profile = profile
        self.url = url
    }

    func publish(source: String, profile: TextDocumentPresentationProfile, url: URL) {
        self.source = source
        self.profile = profile
        self.url = url
    }
}

struct TextRuntimeHarness: View {
    @ObservedObject var input: TextRuntimeInput

    var body: some View {
        TextDocumentPreview(
            source: input.source,
            presentationProfile: input.profile,
            documentURL: input.url,
            isEditable: true,
            replaceSource: { [weak input] source in
                input?.source = source
                return true
            }
        )
    }
}

@MainActor
final class LinkActionRecorder {
    private(set) var actions: [DocumentLinkAction] = []

    func record(_ action: DocumentLinkAction) {
        actions.append(action)
    }
}

@MainActor
final class TextCoordinatorFixture {
    let source: String
    let webView: TextDocumentWebView
    private let coordinator: TextDocumentPreviewCoordinator
    private let window: NSWindow

    init(
        source: String,
        profile: TextDocumentPresentationProfile,
        fileExtension: String,
        referenceNavigator: DocumentReferenceNavigator
    ) throws {
        self.source = source
        coordinator = TextDocumentPreviewCoordinator(
            replaceSource: { _ in true },
            referenceNavigator: referenceNavigator
        )
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(
            DocumentRendererAssetSchemeHandler(),
            forURLScheme: DocumentRendererAssetSchemeHandler.scheme
        )
        configuration.setURLSchemeHandler(
            coordinator.resourceSchemeHandler,
            forURLScheme: DocumentResourceSchemeHandler.scheme
        )
        configuration.userContentController.add(
            coordinator,
            name: TextDocumentPreviewCoordinator.messageHandlerName
        )
        webView = TextDocumentWebView(
            frame: CGRect(x: 0, y: 0, width: 720, height: 520),
            configuration: configuration
        )
        webView.navigationDelegate = coordinator
        window = NSWindow(
            contentRect: webView.frame,
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.contentView = webView
        window.orderFrontRegardless()
        coordinator.update(
            webView,
            source: source,
            presentationProfile: profile,
            documentURL: FileManager.default.temporaryDirectory
                .appendingPathComponent("oneview-link-\(UUID().uuidString).\(fileExtension)"),
            isEditable: true
        )
    }

    func close() {
        coordinator.releaseDocumentResources()
        webView.configuration.userContentController.removeScriptMessageHandler(
            forName: TextDocumentPreviewCoordinator.messageHandlerName
        )
        window.orderOut(nil)
    }
}
