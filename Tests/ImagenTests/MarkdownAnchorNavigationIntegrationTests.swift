import AppKit
import Foundation
@testable import Imagen
import SwiftUI
import Testing
import WebKit

@MainActor
struct MarkdownAnchorNavigationIntegrationTests {
    @Test("A rendered Markdown anchor scrolls inside the shell without opening navigation")
    func internalAnchorNavigatesInsideRendererShell() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("imagen-markdown-anchor-\(UUID().uuidString).md")
        defer { try? FileManager.default.removeItem(at: url) }
        let source = Self.anchorDocumentSource
        let document = EditableTextDocument(url: url, format: .markdown, source: source)
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 720, height: 420),
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.contentViewController = NSHostingController(
            rootView: MarkdownDocumentPreview(
                source: document.source,
                editingProfile: .markdown,
                documentURL: document.url,
                isEditable: true,
                replaceSource: document.replaceSource
            )
        )
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }

        let webView = try await waitForWebView(in: #require(window.contentView))
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "Markdown anchor document"
        ) { $0.source == source }
        _ = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            "document.querySelector('#jump').click(); 'clicked'"
        )
        try await waitUntil("Markdown fragment navigation") {
            let state = try? await MermaidDiagramIntegrationHarness.evaluate(
                webView,
                "`${window.location.hash}|${Math.round(window.scrollY)}`"
            )
            guard let state else { return false }
            let parts = state.split(separator: "|", maxSplits: 1)
            return parts.first == "#target" && (Int(parts.last ?? "0", radix: 10) ?? 0) > 100
        }

        #expect(webView.url?.scheme == DocumentRendererAssetSchemeHandler.scheme)
        #expect(webView.url?.host == "shell")
        #expect(webView.url?.fragment == "target")
    }

    private static let anchorDocumentSource: String = {
        let filler = Array(repeating: "A paragraph that makes the document scrollable.", count: 80)
            .joined(separator: "\n\n")
        return """
        <a id="jump" href="#target">Jump to target</a>

        \(filler)

        <h2 id="target">Target section</h2>
        """
    }()

    private func waitForWebView(
        in view: NSView,
        timeout: Duration = .seconds(2)
    ) async throws -> WKWebView {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            view.layoutSubtreeIfNeeded()
            if let webView = findWebView(in: view) { return webView }
            try await Task.sleep(for: .milliseconds(20))
        }
        return try #require(findWebView(in: view))
    }

    private func findWebView(in view: NSView) -> WKWebView? {
        if let webView = view as? WKWebView { return webView }
        return view.subviews.lazy.compactMap(findWebView).first
    }

    private func waitUntil(
        _ description: String,
        timeout: Duration = .seconds(2),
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
}
