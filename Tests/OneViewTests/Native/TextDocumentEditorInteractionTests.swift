import AppKit
import Foundation
@testable import OneView
import SwiftUI
import Testing
import WebKit

extension TextDocumentEditorIntegrationTests {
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
        window.makeKeyAndOrderFront(nil)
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

    @Test("Native copy, cut, and paste commands use the one editor selection")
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
}
