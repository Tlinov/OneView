import AppKit
import Foundation
@testable import Imagen
import Testing
import WebKit

@MainActor
struct MarkdownShellFailureIntegrationTests {
    @Test("Shell failure page is allowed without becoming the renderer shell")
    func shellFailurePageDoesNotSatisfyRendererShellLoad() async throws {
        let documentURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("imagen-markdown-shell-failure-\(UUID().uuidString).md")
        defer { try? FileManager.default.removeItem(at: documentURL) }

        let shellProvider = FailableShellProvider()
        let configuration = makeConfiguration()
        let coordinator = makeCoordinator(shellProvider: shellProvider, configuration: configuration)
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 720, height: 520), configuration: configuration)
        webView.navigationDelegate = coordinator
        defer { tearDown(webView: webView, configuration: configuration) }

        coordinator.update(
            webView,
            source: "# Broken shell",
            editingProfile: .markdown,
            documentURL: documentURL,
            isEditable: true
        )
        let failureText = try await waitForBodyText(in: webView) { text in
            text.contains(FailableShellProvider.message)
        }
        let bridgeAfterFailure = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            "String(typeof window.ImagenDocumentBridge)"
        )

        shellProvider.shouldFail = false
        coordinator.update(
            webView,
            source: "# Recovered shell",
            editingProfile: .markdown,
            documentURL: documentURL,
            isEditable: true
        )
        let recoveredState = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "recovered renderer shell"
        ) { $0.source == "# Recovered shell" }

        #expect(failureText.contains(FailableShellProvider.message))
        #expect(bridgeAfterFailure == "undefined")
        #expect(shellProvider.loadAttempts == 2)
        #expect(recoveredState.shellLoadCount == 1)
        #expect(recoveredState.source == "# Recovered shell")
    }

    @Test("Web content process termination rebuilds the shell and restores the current document")
    func webContentProcessTerminationRestoresTheDocument() async throws {
        let documentURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("imagen-markdown-process-recovery-\(UUID().uuidString).md")
        defer { try? FileManager.default.removeItem(at: documentURL) }

        let shellProvider = FailableShellProvider()
        shellProvider.shouldFail = false
        let configuration = makeConfiguration()
        let coordinator = makeCoordinator(shellProvider: shellProvider, configuration: configuration)
        let webView = WKWebView(
            frame: CGRect(x: 0, y: 0, width: 720, height: 520),
            configuration: configuration
        )
        webView.navigationDelegate = coordinator
        defer { tearDown(webView: webView, configuration: configuration) }

        coordinator.update(
            webView,
            source: "# Durable shell",
            editingProfile: .markdown,
            documentURL: documentURL,
            isEditable: true
        )
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "initial renderer shell"
        ) { $0.source == "# Durable shell" }

        coordinator.webViewWebContentProcessDidTerminate(webView)
        let restored = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "renderer shell restored after process termination"
        ) { $0.source == "# Durable shell" }

        #expect(shellProvider.loadAttempts == 2)
        #expect(restored.source == "# Durable shell")
        #expect(restored.shellLoadCount == 1)
    }

    private func makeConfiguration() -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.setURLSchemeHandler(
            DocumentRendererAssetSchemeHandler(),
            forURLScheme: DocumentRendererAssetSchemeHandler.scheme
        )
        return configuration
    }

    private func makeCoordinator(
        shellProvider: FailableShellProvider,
        configuration: WKWebViewConfiguration
    ) -> MarkdownDocumentPreview.Coordinator {
        let coordinator = MarkdownDocumentPreview.Coordinator(
            replaceSource: { _ in true },
            shellProvider: shellProvider.callAsFunction
        )
        configuration.setURLSchemeHandler(
            coordinator.resourceSchemeHandler,
            forURLScheme: DocumentResourceSchemeHandler.scheme
        )
        configuration.userContentController.add(
            coordinator,
            name: MarkdownDocumentPreview.Coordinator.messageHandlerName
        )
        return coordinator
    }

    private func tearDown(webView: WKWebView, configuration: WKWebViewConfiguration) {
        configuration.userContentController.removeScriptMessageHandler(
            forName: MarkdownDocumentPreview.Coordinator.messageHandlerName
        )
        webView.navigationDelegate = nil
    }

    private func waitForBodyText(
        in webView: WKWebView,
        timeout: Duration = .seconds(2),
        matching predicate: @escaping (String) -> Bool
    ) async throws -> String {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        var lastText = ""
        while clock.now < deadline {
            lastText = try await MermaidDiagramIntegrationHarness.evaluate(
                webView,
                "document.body?.textContent || ''"
            )
            if predicate(lastText) { return lastText }
            try await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("Timed out waiting for Markdown shell failure page")
        return lastText
    }
}

private final class FailableShellProvider {
    static let message = "Injected renderer shell failure"

    var shouldFail = true
    var loadAttempts = 0

    func callAsFunction() throws -> String {
        loadAttempts += 1
        if shouldFail { throw ShellFailure() }
        return try MarkdownDocumentHTML.shell()
    }

    private struct ShellFailure: LocalizedError {
        var errorDescription: String? {
            FailableShellProvider.message
        }
    }
}
