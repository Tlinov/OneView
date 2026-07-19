import AppKit
import Foundation
@testable import Imagen
import Testing
import WebKit

@Suite(.serialized)
struct MarkdownSelectAllIntegrationTests {
    @MainActor
    @Test("Select All owns the canonical Markdown source across block boundaries")
    func selectAllReplacesTheWholeDocument() async throws {
        let source = "First paragraph.\r\n\r\nSecond paragraph."
        let editorLength = source.replacingOccurrences(of: "\r\n", with: "\n").utf16.count
        let document = EditableTextDocument(
            url: FileManager.default.temporaryDirectory
                .appendingPathComponent("imagen-select-all-\(UUID().uuidString).md"),
            format: .markdown,
            source: source
        )
        let (window, untypedWebView) = try await MermaidDiagramIntegrationHarness.hostedWindow(for: document)
        defer { window.orderOut(nil) }
        let webView = try #require(untypedWebView as? NavigationAwareMarkdownWebView)
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "document-wide Markdown selection"
        ) { $0.source == source }
        _ = try await MermaidDiagramIntegrationHarness.beginEditing(
            webView,
            blockIndex: 1,
            selectionOffset: 4
        )

        let handled = await withCheckedContinuation { continuation in
            webView.selectAllDocumentSource { continuation.resume(returning: $0) }
        }
        #expect(handled)
        let selection = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            """
            (() => {
              const editor = document.querySelector('.imagen-block-editor');
              return `${editor.selectionStart}:${editor.selectionEnd}`;
            })()
            """
        )
        #expect(selection == "0:\(editorLength)")

        let inputClient = try #require(window.firstResponder as? NSTextInputClient)
        inputClient.insertText(
            "Replacement",
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        try await waitUntil { document.source == "Replacement" }
    }

    @MainActor
    private func waitUntil(
        timeout: Duration = .seconds(1),
        _ condition: @escaping @MainActor () -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while !condition(), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(condition())
    }
}
