import AppKit
import Foundation
@testable import Imagen
import Testing
import WebKit

@MainActor
struct MarkdownBridgeRetryTests {
    @Test("A transient native evaluation failure is retried without another SwiftUI update")
    func latestEvaluationFailureRetriesImmediatelyOnce() async throws {
        let harness = try MarkdownBridgeEvaluationRetryHarness(alwaysFails: false)
        defer { harness.close() }

        harness.update("# Recovered in place")
        let state = try await harness.waitForSource("# Recovered in place")
        let injectedFailures = try await harness.evaluate(
            "String(window.__imagenInjectedBridgeLookupFailures)"
        )

        #expect(state.source == "# Recovered in place")
        #expect(injectedFailures == "1")
    }

    @Test("Persistent native evaluation failure stops after one retry")
    func evaluationRetryIsBounded() async throws {
        let harness = try MarkdownBridgeEvaluationRetryHarness(alwaysFails: true)
        defer { harness.close() }

        harness.update("# Cannot evaluate")
        try await harness.waitForEvaluationCount(2)
        try await Task.sleep(for: .milliseconds(200))

        #expect(try await harness.evaluationCount() == 2)
    }
}

@MainActor
private final class MarkdownBridgeEvaluationRetryHarness {
    private let configuration: WKWebViewConfiguration
    private let coordinator: MarkdownDocumentPreviewCoordinator
    private let webView: WKWebView
    private let documentURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("imagen-markdown-evaluation-\(UUID().uuidString).md")

    init(alwaysFails: Bool) throws {
        let shell = try Self.shell(alwaysFails: alwaysFails)
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.setURLSchemeHandler(
            DocumentRendererAssetSchemeHandler(),
            forURLScheme: DocumentRendererAssetSchemeHandler.scheme
        )
        let coordinator = MarkdownDocumentPreviewCoordinator(
            replaceSource: { _ in true },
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

    func update(_ source: String) {
        coordinator.update(
            webView,
            source: source,
            editingProfile: .markdown,
            documentURL: documentURL,
            isEditable: true
        )
    }

    func waitForSource(_ source: String) async throws -> MermaidIntegrationState {
        try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "automatic native evaluation retry"
        ) { $0.source == source }
    }

    func waitForEvaluationCount(_ expected: Int) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(2))
        while clock.now < deadline {
            if try await evaluationCount() >= expected { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("Timed out waiting for \(expected) native bridge evaluations")
    }

    func evaluationCount() async throws -> Int {
        try await Int(evaluate(
            "String(window.__imagenInjectedBridgeEvaluationLookups || 0)"
        )) ?? 0
    }

    func evaluate(_ script: String) async throws -> String {
        try await MermaidDiagramIntegrationHarness.evaluate(webView, script)
    }

    func close() {
        configuration.userContentController.removeScriptMessageHandler(
            forName: MarkdownDocumentPreviewCoordinator.messageHandlerName
        )
        webView.navigationDelegate = nil
        coordinator.releaseDocumentResources()
        try? FileManager.default.removeItem(at: documentURL)
    }

    private static func shell(alwaysFails: Bool) throws -> String {
        var shell = try MarkdownDocumentHTML.shell()
        guard let bridgeExport = shell.range(of: "\"ImagenDocumentBridge\",{"),
              let nonconfigurable = shell.range(
                  of: "configurable:!1",
                  range: bridgeExport.lowerBound ..< shell.endIndex
              )
        else { throw CocoaError(.formatting) }
        shell.replaceSubrange(nonconfigurable, with: "configurable:!0")

        let injection = """
        <script>
        (() => {
          const bridge = window.ImagenDocumentBridge;
          let lookups = 0;
          let evaluationLookups = 0;
          let failures = 0;
          Object.defineProperty(window, 'ImagenDocumentBridge', {
            configurable: true,
            get() {
              lookups += 1;
              if (lookups === 1) return bridge;
              evaluationLookups += 1;
              if (\(alwaysFails ? "true" : "false") || evaluationLookups === 1) {
                failures += 1;
                return null;
              }
              return bridge;
            }
          });
          Object.defineProperty(window, '__imagenInjectedBridgeLookupFailures', {
            configurable: true,
            get() { return failures; }
          });
          Object.defineProperty(window, '__imagenInjectedBridgeEvaluationLookups', {
            configurable: true,
            get() { return evaluationLookups; }
          });
        })();
        </script>
        """
        return shell.replacingOccurrences(
            of: "</body>",
            with: "\(injection)</body>"
        )
    }
}
