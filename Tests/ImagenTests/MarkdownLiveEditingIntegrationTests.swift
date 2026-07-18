import Foundation
@testable import Imagen
import Testing
import WebKit

struct MarkdownLiveEditingIntegrationTests {
    @MainActor
    @Test func renderedBlockRevealsItsMarkdownAndEditsTheDocumentInPlace() async throws {
        let document = EditableTextDocument(
            url: FileManager.default.temporaryDirectory
                .appendingPathComponent("imagen-live-edit-\(UUID().uuidString).md"),
            format: .markdown,
            source: "# Before\n\nBody"
        )
        let (window, webView) = try await MermaidDiagramIntegrationHarness.hostedWindow(for: document)
        defer { window.orderOut(nil) }
        let initial = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "initial editable Markdown document"
        ) { $0.source == document.source }

        try await beginEditingFirstBlock(in: webView)
        let revealedSource = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            "document.querySelector('.imagen-block-editor')?.value || ''"
        )
        #expect(revealedSource.hasPrefix("# Before"))

        _ = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            "window.ImagenDocumentBridge.replaceActiveSource('## After'); 'changed'"
        )
        try await waitUntil { document.source == "## After\n\nBody" }
        let headingLevel = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            "document.querySelector('.imagen-block-editor')?.dataset.headingLevel || ''"
        )
        #expect(headingLevel == "2")
        #expect(document.isModified)

        _ = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            "window.ImagenDocumentBridge.finishEditing(); 'finishing'"
        )
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "edited heading rendered back into the document"
        ) { $0.source == "## After\n\nBody" && $0.commitCount > initial.commitCount }
        let renderedHeading = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            "document.querySelector('#document h2')?.textContent || ''"
        )
        #expect(renderedHeading == "After")

        document.replaceSource("# External update\n\nBody")
        let external = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "native update after an editor-owned render"
        ) { $0.source == "# External update\n\nBody" }
        #expect(external.committedRevision > initial.committedRevision + 1)
    }

    @MainActor
    @Test func rejectedRevisionCanBeEditedAndFollowedByANativeUpdate() async throws {
        let document = EditableTextDocument(
            url: FileManager.default.temporaryDirectory
                .appendingPathComponent("imagen-live-recovery-\(UUID().uuidString).md"),
            format: .markdown,
            source: "# Stable"
        )
        let (window, webView) = try await MermaidDiagramIntegrationHarness.hostedWindow(for: document)
        defer { window.orderOut(nil) }
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "stable Markdown before rejected edit"
        ) { $0.source == "# Stable" }

        let rejected = "# Stable\n\n```mermaid\nnot-a-real-diagram\n  broken syntax\n```\n"
        document.replaceSource(rejected)
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "rejected Markdown revision"
        ) { $0.lastError != nil }
        _ = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            "document.querySelector('#document-error:not([hidden]) button')?.click(); 'editing'"
        )
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "lazy editor for the rejected diagram"
        ) { $0.editorBlockIndex != nil }

        let fixedBlock = "```mermaid\nflowchart LR\n  A --> B\n```\n"
        let fixedDocument = "# Stable\n\n\(fixedBlock)"
        _ = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            "window.ImagenDocumentBridge.replaceActiveSource('```mermaid\\nflowchart LR\\n  A --> B\\n```'); 'fixed'"
        )
        try await waitUntil { document.source == fixedDocument }
        _ = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            "window.ImagenDocumentBridge.finishEditing(); 'finishing'"
        )
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "corrected rejected Markdown revision"
        ) { $0.source == fixedDocument && $0.lastError == nil }

        document.replaceSource("# Native after recovery")
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "native update after rejected-revision recovery"
        ) { $0.source == "# Native after recovery" }
    }

    @MainActor
    private func beginEditingFirstBlock(in webView: WKWebView) async throws {
        _ = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            """
            (() => {
              const block = document.querySelector('.imagen-block');
              const bounds = block.getBoundingClientRect();
              block.dispatchEvent(new PointerEvent('pointerdown', {
                bubbles: true,
                button: 0,
                clientX: bounds.left + 8,
                clientY: bounds.top + 8
              }));
              return 'editing';
            })()
            """
        )
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "lazy Markdown editor"
        ) { $0.editorBlockIndex == 0 }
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
