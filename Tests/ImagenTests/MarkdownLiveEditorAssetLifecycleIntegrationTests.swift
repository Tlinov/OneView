import AppKit
import Foundation
@testable import Imagen
import Testing
import WebKit

@Suite(.serialized)
struct MarkdownEditorAssetLifecycleTests {
    @MainActor
    @Test("A real WKWebView loads the local editor only on first edit")
    func editorAssetIsLazyAndPersistent() async throws {
        let harness = LazyEditorAssetHarness()
        defer { harness.close() }

        let source = "# Lazy editor\n\nPlain Markdown does not need CodeMirror."
        let plain = try await harness.load(source)

        #expect(harness.editorAssetRequests == 0)
        #expect(plain.editorAssetLoads == 0)
        #expect(plain.editorAssetRequests == 0)

        let cold = try await harness.beginEditing(block: 0)
        #expect(harness.editorAssetRequests == 1)
        #expect(cold.editorAssetLoads == 1)
        #expect(cold.editorAssetRequests == 1)

        let warm = try await harness.beginEditing(block: 1)
        #expect(warm.editorBlockIndex == 1)
        #expect(harness.editorAssetRequests == 1)
        #expect(warm.editorAssetLoads == 1)
        #expect(warm.editorAssetRequests == 1)
        #expect(warm.resourceURLs.allSatisfy(Self.isLocalResource))
    }

    @MainActor
    @Test("A local editor asset failure remains readable instead of disappearing")
    func editorAssetFailureIsVisible() async throws {
        let harness = LazyEditorAssetHarness(editorAvailable: false)
        defer { harness.close() }
        _ = try await harness.load("# Editor failure")

        let message = try await harness.beginEditingByClick()

        #expect(harness.editorAssetRequests == 1)
        #expect(message.contains("Редактор исходника недоступен"))
        #expect(message.contains("Локальный модуль редактора не загрузился"))
    }

    @MainActor
    @Test("A failed local editor load can retry without rebuilding the document shell")
    func editorAssetFailureCanRetry() async throws {
        let harness = LazyEditorAssetHarness(editorAvailable: false)
        defer { harness.close() }
        _ = try await harness.load("# Retry editor")
        let failure = try await harness.beginEditingByClick()
        #expect(failure.contains("Редактор исходника недоступен"))

        harness.makeEditorAvailable()
        let recovered = try await harness.beginEditing(block: 0)

        #expect(recovered.editorBlockIndex == 0)
        #expect(recovered.editorAssetLoads == 1)
        #expect(recovered.editorAssetRequests == 2)
        #expect(harness.editorAssetRequests == 2)
    }

    @MainActor
    @Test("A rejected revision stays atomic when its local editor asset is unavailable")
    func rejectedRevisionSurvivesEditorAssetFailure() async throws {
        let harness = LazyEditorAssetHarness(editorAvailable: false)
        defer { harness.close() }
        let stableSource = "# Stable document\n\nThe committed version must remain visible."
        let stable = try await harness.load(stableSource)
        let stableHTML = try await harness.documentHTML()
        let rejectedSource = """
        # Rejected document

        ```mermaid
        not-a-real-diagram
          broken syntax
        ```
        """
        try await harness.reject(rejectedSource, revision: stable.committedRevision + 1)

        let message = try await harness.activateRejectedSource()
        let retainedHTML = try await harness.documentHTML()
        let retainedState = try await harness.state()

        #expect(message.contains("Редактор исходника недоступен"))
        #expect(stableHTML == retainedHTML)
        #expect(retainedState.source == stableSource)
        #expect(harness.editorAssetRequests == 1)
    }

    private static func isLocalResource(_ value: String) -> Bool {
        !value.lowercased().hasPrefix("http://") && !value.lowercased().hasPrefix("https://")
    }
}

@MainActor
private final class LazyEditorAssetHarness {
    private static let editorAsset = "markdown-live-editor.min.js"

    private let rendererAssets: CountingRendererAssetSchemeHandler
    private let coordinator: MarkdownDocumentPreviewCoordinator
    private let configuration = WKWebViewConfiguration()
    private let webView: WKWebView
    private let window: NSWindow

    var editorAssetRequests: Int {
        rendererAssets.requestCount(for: Self.editorAsset)
    }

    init(editorAvailable: Bool = true) {
        rendererAssets = CountingRendererAssetSchemeHandler(
            unavailableAssets: editorAvailable ? [] : [Self.editorAsset]
        )
        coordinator = MarkdownDocumentPreviewCoordinator(replaceSource: { _ in true })
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.setURLSchemeHandler(
            rendererAssets,
            forURLScheme: DocumentRendererAssetSchemeHandler.scheme
        )
        configuration.setURLSchemeHandler(
            coordinator.resourceSchemeHandler,
            forURLScheme: DocumentResourceSchemeHandler.scheme
        )
        configuration.userContentController.add(
            coordinator,
            name: MarkdownDocumentPreviewCoordinator.messageHandlerName
        )
        webView = WKWebView(
            frame: CGRect(x: 0, y: 0, width: 720, height: 520),
            configuration: configuration
        )
        webView.navigationDelegate = coordinator
        window = NSWindow(
            contentRect: webView.frame,
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = webView
        window.orderFrontRegardless()
    }

    func load(_ source: String) async throws -> MermaidIntegrationState {
        coordinator.update(
            webView,
            source: source,
            editingProfile: .markdown,
            documentURL: FileManager.default.temporaryDirectory
                .appendingPathComponent("imagen-lazy-editor-\(UUID().uuidString).md"),
            isEditable: true
        )
        return try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "plain Markdown without the editor asset"
        ) { $0.source == source && !$0.pending }
    }

    func beginEditing(block: Int) async throws -> MermaidIntegrationState {
        _ = try await MermaidDiagramIntegrationHarness.beginEditing(
            webView,
            blockIndex: block,
            selectionOffset: 0
        )
        return try await MermaidDiagramIntegrationHarness.rendererState(webView)
    }

    func makeEditorAvailable() {
        rendererAssets.makeAvailable(Self.editorAsset)
    }

    func beginEditingByClick() async throws -> String {
        _ = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            """
            (() => {
              const block = document.querySelector('.imagen-block');
              block.dispatchEvent(new MouseEvent('click', { bubbles: true, button: 0 }));
              return 'started';
            })()
            """
        )
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(2))
        while clock.now < deadline {
            let message = try await MermaidDiagramIntegrationHarness.evaluate(
                webView,
                "document.querySelector('#document-error:not([hidden])')?.textContent || ''"
            )
            if !message.isEmpty { return message }
            try await Task.sleep(for: .milliseconds(20))
        }
        return ""
    }

    func reject(_ source: String, revision: Int) async throws {
        try await MermaidDiagramIntegrationHarness.beginRejectedUpdate(
            webView,
            revision: revision,
            source: source
        )
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "rejected document before lazy editor activation"
        ) { $0.lastError != nil }
    }

    func activateRejectedSource() async throws -> String {
        _ = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            """
            (() => {
              document.querySelector('#document-error:not([hidden]) button')?.click();
              return 'started';
            })()
            """
        )
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(2))
        while clock.now < deadline {
            let message = try await MermaidDiagramIntegrationHarness.evaluate(
                webView,
                "document.querySelector('#document-error:not([hidden])')?.textContent || ''"
            )
            if message.contains("Редактор исходника недоступен") { return message }
            try await Task.sleep(for: .milliseconds(20))
        }
        return ""
    }

    func documentHTML() async throws -> String {
        try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            "document.querySelector('#document')?.innerHTML || ''"
        )
    }

    func state() async throws -> MermaidIntegrationState {
        try await MermaidDiagramIntegrationHarness.rendererState(webView)
    }

    func close() {
        window.orderOut(nil)
        configuration.userContentController.removeScriptMessageHandler(
            forName: MarkdownDocumentPreviewCoordinator.messageHandlerName
        )
        webView.navigationDelegate = nil
        coordinator.releaseDocumentResources()
    }
}

private final class CountingRendererAssetSchemeHandler: NSObject, WKURLSchemeHandler, @unchecked Sendable {
    private let rendererAssets = DocumentRendererAssetSchemeHandler()
    private let lock = NSLock()
    private var unavailableAssets: Set<String>
    private var requestCounts: [String: Int] = [:]

    init(unavailableAssets: Set<String>) {
        self.unavailableAssets = unavailableAssets
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        if let asset = urlSchemeTask.request.url?.lastPathComponent {
            let isUnavailable = lock.withLock {
                requestCounts[asset, default: 0] += 1
                return unavailableAssets.contains(asset)
            }
            if isUnavailable {
                urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
                return
            }
        }
        rendererAssets.webView(webView, start: urlSchemeTask)
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
        rendererAssets.webView(webView, stop: urlSchemeTask)
    }

    func requestCount(for asset: String) -> Int {
        lock.withLock { requestCounts[asset, default: 0] }
    }

    func makeAvailable(_ asset: String) {
        _ = lock.withLock { unavailableAssets.remove(asset) }
    }
}
