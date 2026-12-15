import AppKit
import Foundation
@testable import OneView
import SwiftUI
import Testing
import WebKit

extension TextDocumentEditorIntegrationTests {
    @Test("Document, table, diagram, and error source scroll without scrollbar decoration")
    func documentAndEmbeddedWidgetsScrollWithoutScrollbarDecoration() async throws {
        let source = scrollDecorationFixtureSource
        let document = EditableTextDocument(
            url: temporaryURL(extension: "md"),
            format: .markdown,
            source: source
        )
        let (window, webView) = try await MermaidDiagramIntegrationHarness.hostedWindow(for: document)
        defer { window.orderOut(nil) }
        window.setContentSize(CGSize(width: 480, height: 860))
        window.contentView?.layoutSubtreeIfNeeded()
        let editor = try #require(webView as? TextDocumentWebView)
        try await waitUntil("resized document viewport settles") {
            editor.viewportController.isSettled
        }
        let state = try await waitForSource(source, in: webView)
        #expect(state.engines == ["beautiful", "error"])

        let json = try await MermaidDiagramIntegrationHarness.callAsync(webView, scrollDecorationSnapshotScript)
        let data = try #require(json.data(using: .utf8))
        let snapshot = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let scrollers = try #require(snapshot["scrollers"] as? [[String: Any]])
        #expect(scrollers.count == 4)
        for scroller in scrollers {
            let name = scroller["name"] as? String ?? "missing"
            let range = try #require(scroller["range"] as? Double)
            let moved = try #require(scroller["moved"] as? Double)
            #expect(scroller["hidden"] as? Bool == true, "\(name) retains scrollbar decoration")
            #expect(scroller["gutter"] as? Double == 0, "\(name) reserves a scrollbar gutter")
            #expect(range >= 0)
            if name == "table" || name == "document" {
                #expect(range > 0, "\(name) fixture has no overflow")
            }
            #expect(moved == min(80, range), "\(name) does not preserve its available scroll range")
        }
        #expect(snapshot["editable"] as? Bool == true)
        #expect(snapshot["source"] as? String == source)
        #expect(document.source == source)
    }

    @Test("Text opens without a caret; focus and Escape transfer keyboard ownership")
    func readingHasNoCaretUntilEditorFocusAndEscapeReturnsNavigation() async throws {
        let document = EditableTextDocument(
            url: temporaryURL(extension: "md"),
            format: .markdown,
            source: "# Reading\n\nEditable text"
        )
        let (window, webView) = try await MermaidDiagramIntegrationHarness.hostedWindow(for: document)
        defer { window.orderOut(nil) }
        _ = try await waitForSource(document.source, in: webView)
        let editor = try #require(webView as? TextDocumentWebView)
        #expect(!editor.isEditingDocument)
        let initialFocus = try await MermaidDiagramIntegrationHarness.callAsync(
            webView,
            "return String(document.querySelector('.cm-content') === document.activeElement);"
        )
        #expect(initialFocus == "false")
        NativeTestApplication.order(window, asKey: true)
        #expect(window.makeFirstResponder(editor))
        _ = try await MermaidDiagramIntegrationHarness.callAsync(
            webView,
            "document.querySelector('.cm-content').focus(); return 'focused';"
        )
        try await waitUntil("editor focus reaches native navigation") { editor.isEditingDocument }
        _ = try await MermaidDiagramIntegrationHarness.callAsync(
            webView,
            """
            document.querySelector('.cm-content').dispatchEvent(new KeyboardEvent('keydown', {
                key: 'Escape', code: 'Escape', bubbles: true, cancelable: true
            })); return 'escaped';
            """
        )
        try await waitUntil("Escape returns file navigation") { !editor.isEditingDocument }
        #expect(document.source == "# Reading\n\nEditable text")
    }

    @Test("Standalone Mermaid opens as a diagram and keeps its exact source")
    func standaloneMermaidRendersBeforeSourceReveal() async throws {
        let source = "flowchart LR\n A[Начало] --> B[Готово]"
        let document = EditableTextDocument(
            url: temporaryURL(extension: "mmd"),
            format: .mermaid,
            source: source
        )
        let (window, webView) = try await MermaidDiagramIntegrationHarness.hostedWindow(for: document)
        defer { window.orderOut(nil) }
        let state = try await waitForSource(source, in: webView)
        #expect(state.engines == ["beautiful"])
        #expect(try await diagramCount(in: webView) == 1)

        _ = try await MermaidDiagramIntegrationHarness.callAsync(
            webView,
            "window.OneViewDocumentBridge.revealSource(0); return 'revealed';"
        )
        #expect(try await diagramCount(in: webView) == 0)
        let visible = try await MermaidDiagramIntegrationHarness.callAsync(webView, """
        const text=[...document.querySelectorAll('.cm-line')].map(line=>line.textContent).join('\\n');
        document.querySelector('.cm-content').blur();
        return text;
        """)
        #expect(visible == source)
        _ = try await MermaidDiagramIntegrationHarness.waitForState(webView, description: "diagram after editing") {
            $0.diagrams.count == 1 && $0.source == source
        }
        #expect(try await currentSource(in: webView) == source)
    }

    @Test("A native marked-text composition commits Cyrillic and CJK into the editor")
    func nativeIMECompositionUsesTheCanonicalSource() async throws {
        let source = "До\n\nПосле"
        let insertedText = "Привет世界"
        let expected = "До\n\(insertedText)\nПосле"
        let document = EditableTextDocument(
            url: temporaryURL(extension: "md"),
            format: .markdown,
            source: source
        )
        let (window, webView) = try await MermaidDiagramIntegrationHarness.hostedWindow(for: document)
        defer { window.orderOut(nil) }
        _ = try await waitForSource(source, in: webView)
        _ = try await MermaidDiagramIntegrationHarness.callAsync(
            webView,
            """
            window.OneViewDocumentBridge.revealSource(offset);
            return String(window.OneViewDocumentBridge.inspect().editor.selection.head);
            """,
            arguments: ["offset": "До\n".utf16.count]
        )
        try focusEditor(in: webView)
        let inputClient = try #require(window.firstResponder as? NSTextInputClient)
        inputClient.setMarkedText(
            insertedText,
            selectedRange: NSRange(location: insertedText.utf16.count, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        inputClient.unmarkText()

        try await waitUntil("native IME commit reaches Swift") {
            document.source == expected
        }
        #expect(try await currentSource(in: webView) == expected)
    }

    @Test("Native copy, cut, and paste commands use the one editor selection", .requiresDesktop)
    func nativeClipboardCommandsUseTheCanonicalSelection() async throws {
        let source = "Clipboard Привет 世界 \(UUID().uuidString)"
        let replacement = "Вставлено 世界 \(UUID().uuidString)"
        let document = EditableTextDocument(
            url: temporaryURL(extension: "txt"),
            format: .source(.plain),
            source: source
        )
        let (window, webView) = try await MermaidDiagramIntegrationHarness.hostedWindow(for: document)
        defer { window.orderOut(nil) }
        let textWebView = try #require(webView as? TextDocumentWebView)
        _ = try await waitForSource(source, in: webView)
        try focusEditor(in: webView)
        #expect(try await perform(textWebView.selectAllDocumentSource))

        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        #expect(NSApp.sendAction(#selector(NSText.copy(_:)), to: window.firstResponder, from: nil))
        try await waitUntil("copy reaches the pasteboard") {
            pasteboard.string(forType: .string) == source
        }

        #expect(NSApp.sendAction(#selector(NSText.cut(_:)), to: window.firstResponder, from: nil))
        try await waitUntil("cut reaches the canonical source") {
            document.source.isEmpty
        }
        #expect(try await currentSource(in: webView).isEmpty)

        pasteboard.clearContents()
        pasteboard.setString(replacement, forType: .string)
        #expect(NSApp.sendAction(#selector(NSText.paste(_:)), to: window.firstResponder, from: nil))
        try await waitUntil("paste reaches the canonical source") {
            document.source == replacement
        }
        #expect(try await currentSource(in: webView) == replacement)
    }

    private var scrollDecorationFixtureSource: String {
        let headers = (0 ..< 48).map { "Col\($0)" }
        let separator = Array(repeating: "---", count: headers.count)
        let table = [headers, separator, headers].map { "| " + $0.joined(separator: " | ") + " |" }
            .joined(separator: "\n")
        return """
        # Scrollable document

        \(table)

        ```mermaid
        flowchart LR
          A[First wide node] --> B[Second wide node] --> C[Third wide node] --> D[Last wide node]
        ```

        ```mermaid
        not-a-real-diagram
        \(String(repeating: "X", count: 512))
        ```

        \(String(repeating: "A paragraph below the embedded widgets.\n\n", count: 50))
        """
    }

    private var scrollDecorationSnapshotScript: String {
        """
        const table = document.querySelector('.oneview-table-widget');
        const diagram = document.querySelector('.oneview-diagram[data-block-index="0"]')?.shadowRoot;
        const failure = document.querySelector('.oneview-diagram[data-block-index="1"]')?.shadowRoot;
        const details = failure?.querySelector('details');
        if (!details) throw new Error('Diagram error disclosure is missing');
        details.open = true;
        const inspect = (name, node, horizontal) => {
          if (!node || !node.isConnected) throw new Error(`${name} live scroller is missing`);
          const style = getComputedStyle(node);
          const scrollbar = getComputedStyle(node, '::-webkit-scrollbar');
          const range = horizontal ? node.scrollWidth - node.clientWidth : node.scrollHeight - node.clientHeight;
          const property = horizontal ? 'scrollLeft' : 'scrollTop';
          node[property] = 0;
          node[property] = Math.min(80, range);
          const border = (parseFloat(style.borderLeftWidth) || 0) + (parseFloat(style.borderRightWidth) || 0);
          return {
            name, range, moved: node[property],
            hidden: style.scrollbarWidth === 'none' && scrollbar.display === 'none',
            gutter: node.offsetWidth - node.clientWidth - border,
          };
        };
        const scrollers = [
          inspect('table', table, true),
          inspect('diagram', diagram?.querySelector('.diagram-canvas'), true),
          inspect('error source', failure?.querySelector('pre'), true),
          inspect('document', document.querySelector('.cm-scroller'), false),
        ];
        const state = window.OneViewDocumentBridge.inspect();
        return JSON.stringify({ scrollers, editable: state.editor.editable, source: state.source });
        """
    }
}
