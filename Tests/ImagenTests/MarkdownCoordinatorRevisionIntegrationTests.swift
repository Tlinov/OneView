import Foundation
@testable import Imagen
import Testing
import WebKit

@MainActor
struct MarkdownRevisionIntegrationTests {
    @Test("Native bridge updates match the bundled shell protocol")
    func nativeUpdateUsesTheBundledBridgeVersion() async throws {
        let harness = try MarkdownRevisionHarness()
        defer { harness.close() }

        harness.update("# Protocol proof")
        let state = try await harness.waitForSource(
            "# Protocol proof",
            description: "native bridge update"
        )
        let bridgeVersion = try await harness.evaluate(
            "String(window.ImagenDocumentBridge.version)"
        )

        #expect(state.committedRevision > 0)
        #expect(Int(bridgeVersion) == MarkdownDocumentBridgeUpdate.protocolVersion)
    }

    @Test("A newer A is not suppressed by an obsolete A in flight")
    func repeatedSourceAfterInterveningRevisionIsPublished() async throws {
        let harness = try MarkdownRevisionHarness()
        defer { harness.close() }

        harness.update("# Stable")
        _ = try await harness.waitForSource("# Stable", description: "initial document")

        harness.update(Self.delayedDiagramSource)
        try await harness.waitForDelayedRenderToStart()

        harness.update("# B")
        let middle = try await harness.waitForSource("# B", description: "intervening B revision")

        harness.update(Self.delayedDiagramSource)
        let newest = try await harness.waitForSource(
            Self.delayedDiagramSource,
            description: "newest A revision"
        )

        try await harness.releaseDelayedRender()
        let settled = try await harness.state()

        #expect(newest.committedRevision > middle.committedRevision)
        #expect(settled.source == Self.delayedDiagramSource)
        #expect(settled.committedRevision == newest.committedRevision)
    }

    @Test("An editor input invalidates an older native render before it can replace the editor")
    func editorInputWinsAgainstInFlightNativeRender() async throws {
        let harness = try MarkdownRevisionHarness()
        defer { harness.close() }

        harness.update("# Before")
        let initial = try await harness.waitForSource("# Before", description: "initial editable document")

        harness.update(Self.delayedDiagramSource)
        try await harness.waitForDelayedRenderToStart()
        _ = try await MermaidDiagramIntegrationHarness.callAsync(
            harness.webView,
            """
            const bridge = window.ImagenDocumentBridge;
            await bridge.beginEditing(0);
            bridge.replaceActiveSource('# Edited');
            return 'edited';
            """
        )
        try await harness.waitForSourceChange("# Edited")

        // SwiftUI publishes the model change back to the coordinator in the
        // same way as TextDocumentCanvas does in the running application.
        harness.update("# Edited")
        try await harness.releaseDelayedRender()

        let settled = try await harness.state()
        let editorSource = try await harness.evaluate(
            "document.querySelector('.imagen-block-editor')?.value || ''"
        )

        #expect(settled.source == "# Edited")
        #expect(settled.commitCount == initial.commitCount)
        #expect(editorSource == "# Edited")
    }

    @Test("An editor finish without input still reserves its bridge revision")
    func editorFinishWithoutInputDoesNotCollideWithNavigation() async throws {
        let harness = try MarkdownRevisionHarness()
        defer { harness.close() }

        harness.update("# Before")
        let initial = try await harness.waitForSource("# Before", description: "initial document")
        _ = try await MermaidDiagramIntegrationHarness.callAsync(
            harness.webView,
            """
            const bridge = window.ImagenDocumentBridge;
            await bridge.beginEditing(0);
            bridge.finishEditing();
            return 'finishing';
            """
        )
        let editorCommit = try await harness.waitForCommit(after: initial.commitCount)

        harness.update("# After")
        let navigated = try await harness.waitForSource("# After", description: "post-editor navigation")

        #expect(editorCommit.committedRevision > initial.committedRevision)
        #expect(navigated.committedRevision > editorCommit.committedRevision)
    }

    @Test("Rejected late editor input still advances the shared bridge clock")
    func frozenEditorClockCannotCollideWithNavigation() async throws {
        let harness = try MarkdownRevisionHarness()
        defer { harness.close() }

        harness.update("# Before")
        _ = try await harness.waitForSource("# Before", description: "initial frozen document")
        _ = try await MermaidDiagramIntegrationHarness.beginEditing(harness.webView, blockIndex: 0)

        harness.queueLateEditorInputs()
        harness.update("# Before", isEditable: false)
        try await harness.waitForLateEditorInputs()
        harness.update(
            "# After",
            documentURL: harness.nextDocumentURL,
            isEditable: true
        )
        let navigated = try await harness.waitForSource(
            "# After",
            description: "navigation after rejected late editor revisions"
        )

        #expect(navigated.source == "# After")
        #expect(harness.latestSourceChange == nil)
    }

    @Test("A pending document keeps the visible document viewport until its atomic commit")
    func navigationResetsTheViewportOnlyAfterTheReplacementCommits() async throws {
        let harness = try MarkdownRevisionHarness()
        defer { harness.close() }

        harness.update("# Before")
        _ = try await harness.waitForSource("# Before", description: "initial document")
        harness.webView.setMagnification(1.6, centeredAt: CGPoint(x: 240, y: 180))
        #expect(abs(harness.webView.magnification - 1.6) < 0.001)

        harness.update(
            Self.delayedDiagramSource,
            documentURL: harness.nextDocumentURL
        )
        try await harness.waitForDelayedRenderToStart()
        let pending = try await harness.state()

        #expect(pending.source == "# Before")
        #expect(abs(harness.webView.magnification - 1.6) < 0.001)

        try await harness.releaseDelayedRender()
        _ = try await harness.waitForSource(
            Self.delayedDiagramSource,
            description: "replacement document"
        )
        #expect(abs(harness.webView.magnification - 1) < 0.001)
    }

    private static let delayedDiagramSource = """
    # A

    ```mermaid
    flowchart LR
      ABA_DELAY[A] --> B
    ```
    """
}

@MainActor
private final class MarkdownRevisionHarness {
    private let configuration: WKWebViewConfiguration
    private let coordinator: MarkdownDocumentPreviewCoordinator
    fileprivate let webView: WKWebView
    private let sourceChanges = MarkdownSourceChangeRecorder()
    private let documentURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("imagen-markdown-revision-\(UUID().uuidString).md")
    var nextDocumentURL: URL {
        documentURL.deletingLastPathComponent()
            .appendingPathComponent("imagen-markdown-next-\(UUID().uuidString).md")
    }

    var latestSourceChange: String? {
        sourceChanges.latest
    }

    init() throws {
        let shell = try Self.shellWithDelayedFirstDiagram()
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.setURLSchemeHandler(
            DocumentRendererAssetSchemeHandler(),
            forURLScheme: DocumentRendererAssetSchemeHandler.scheme
        )
        let sourceChanges = sourceChanges
        let coordinator = MarkdownDocumentPreviewCoordinator(
            replaceSource: {
                sourceChanges.latest = $0
                return true
            },
            shellProvider: { shell }
        )
        configuration.setURLSchemeHandler(
            coordinator.resourceSchemeHandler,
            forURLScheme: DocumentResourceSchemeHandler.scheme
        )
        configuration.userContentController.add(
            coordinator,
            name: MarkdownDocumentPreviewCoordinator.messageHandlerName
        )
        let webView = WKWebView(
            frame: CGRect(x: 0, y: 0, width: 720, height: 520),
            configuration: configuration
        )
        webView.navigationDelegate = coordinator

        self.configuration = configuration
        self.coordinator = coordinator
        self.webView = webView
    }

    func update(
        _ source: String,
        documentURL: URL? = nil,
        isEditable: Bool = true
    ) {
        coordinator.update(
            webView,
            source: source,
            editingProfile: .markdown,
            documentURL: documentURL ?? self.documentURL,
            isEditable: isEditable
        )
    }

    func state() async throws -> MermaidIntegrationState {
        try await MermaidDiagramIntegrationHarness.rendererState(webView)
    }

    func waitForSource(_ source: String, description: String) async throws -> MermaidIntegrationState {
        try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: description
        ) { $0.source == source }
    }

    func waitForCommit(after commitCount: Int) async throws -> MermaidIntegrationState {
        try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "editor-owned commit acknowledgement"
        ) { $0.commitCount > commitCount && !$0.pending }
    }

    func evaluate(_ script: String) async throws -> String {
        try await MermaidDiagramIntegrationHarness.evaluate(webView, script)
    }

    func waitForSourceChange(_ source: String) async throws {
        try await wait(description: "editor source change") { [sourceChanges] in
            sourceChanges.latest == source
        }
    }

    func waitForDelayedRenderToStart() async throws {
        try await waitForJavaScriptFlag("__imagenDelayedRenderStarted")
    }

    func queueLateEditorInputs() {
        webView.evaluateJavaScript(
            """
            (() => {
              const bridge = window.ImagenDocumentBridge;
              bridge.replaceActiveSource('# Rejected late input 1');
              bridge.replaceActiveSource('# Rejected late input 2');
              window.__imagenLateEditorInputsFinished = true;
            })()
            """,
            completionHandler: nil
        )
    }

    func waitForLateEditorInputs() async throws {
        try await waitForJavaScriptFlag("__imagenLateEditorInputsFinished")
        await Task.yield()
    }

    func releaseDelayedRender() async throws {
        _ = try await evaluate("window.__imagenReleaseDelayedRender?.(); 'released'")
        try await waitForJavaScriptFlag("__imagenDelayedRenderSettled")
    }

    func close() {
        configuration.userContentController.removeScriptMessageHandler(
            forName: MarkdownDocumentPreviewCoordinator.messageHandlerName
        )
        webView.navigationDelegate = nil
        coordinator.releaseDocumentResources()
        try? FileManager.default.removeItem(at: documentURL)
    }

    private func waitForJavaScriptFlag(_ name: String) async throws {
        try await wait(description: name) { [webView] in
            let value = try? await MermaidDiagramIntegrationHarness.evaluate(
                webView,
                "String(Boolean(window.\(name)))"
            )
            return value == "true"
        }
    }

    private func wait(
        description: String,
        timeout: Duration = .seconds(3),
        condition: () async -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("Timed out waiting for \(description)")
    }

    private static func shellWithDelayedFirstDiagram() throws -> String {
        let gate = """
        <script>
        (() => {
          const originalRender = globalThis.MermaidDiagramRenderer.prototype.render;
          let didDelay = false;
          globalThis.MermaidDiagramRenderer.prototype.render = function(source, context) {
            if (didDelay || !source.includes('ABA_DELAY')) {
              return originalRender.call(this, source, context);
            }
            didDelay = true;
            globalThis.__imagenDelayedRenderStarted = true;
            return new Promise((resolve, reject) => {
              globalThis.__imagenReleaseDelayedRender = () => {
                globalThis.__imagenReleaseDelayedRender = null;
                Promise.resolve(originalRender.call(this, source, context)).then(
                  (value) => {
                    globalThis.__imagenDelayedRenderSettled = true;
                    resolve(value);
                  },
                  (error) => {
                    globalThis.__imagenDelayedRenderSettled = true;
                    reject(error);
                  }
                );
              };
            });
          };
        })();
        </script>
        """
        return try MarkdownDocumentHTML.shell().replacingOccurrences(
            of: "</head>",
            with: "\(gate)</head>"
        )
    }
}

private final class MarkdownSourceChangeRecorder {
    var latest: String?
}
