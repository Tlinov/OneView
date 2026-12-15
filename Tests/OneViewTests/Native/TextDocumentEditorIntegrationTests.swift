import AppKit
import Foundation
@testable import OneView
import SwiftUI
import Testing
import WebKit

@MainActor
@Suite(.serialized)
struct TextDocumentEditorIntegrationTests {
    @Test("One CodeMirror owns a complete Markdown document")
    func oneEditorOwnsTheWholeVerticalDocument() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-text-runtime-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try onePixelPNG().write(to: directory.appendingPathComponent("pixel.png"))
        let source = completeMarkdownSource
        let document = EditableTextDocument(
            url: directory.appendingPathComponent("document.md"),
            format: .markdown,
            source: source
        )
        let (window, webView) = try await MermaidDiagramIntegrationHarness.hostedWindow(for: document)
        defer { window.orderOut(nil) }
        let state = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "complete one-editor Markdown"
        ) { $0.source == source && $0.engines == ["beautiful"] }
        #expect(state.source == source)
        try await verifyCompleteMarkdownStructure(state, in: webView)
        try await verifyRepeatedCaretMovesKeepOneEditor(source: source, in: webView)
    }

    @Test("Markdown, TXT, JSON, and Mermaid reuse one editor without an empty commit")
    func formatsReuseOnePersistentEditor() async throws {
        let input = TextRuntimeInput(
            source: "# Markdown\n\nBefore",
            profile: .markdown,
            url: temporaryURL(extension: "md")
        )
        let controller = NSHostingController(rootView: TextRuntimeHarness(input: input))
        let window = makeWindow(controller: controller)
        defer { window.orderOut(nil) }
        let webView = try await waitForWebView(in: controller.view)
        let initial = try await waitForSource(input.source, in: webView)
        #expect(initial.commitCount == 1)

        let changes: [TextDocumentChange] = [
            TextDocumentChange(
                source: "plain text\n\nwith blank line",
                profile: .source(.plain),
                url: temporaryURL(extension: "txt")
            ),
            TextDocumentChange(
                source: #"{"name":"OneView","items":[1,2,3]}"#,
                profile: .source(.json),
                url: temporaryURL(extension: "json")
            ),
            TextDocumentChange(
                source: "flowchart LR\n A[Start] --> B[Done]",
                profile: .mermaid,
                url: temporaryURL(extension: "mmd")
            ),
        ]
        var previousSource = input.source
        for change in changes {
            input.publish(source: change.source, profile: change.profile, url: change.url)
            let during = try await MermaidDiagramIntegrationHarness.rendererState(webView)
            #expect(during.source == previousSource || during.source == change.source)
            #expect(!during.source.isEmpty)
            let committed = try await waitForSource(change.source, in: webView)
            #expect(committed.source == change.source)
            #expect(try await editorCount(in: webView) == 1)
            previousSource = change.source
        }

        let runtime = try await jsonObject(
            in: webView,
            script: "JSON.stringify(window.OneViewDocumentBridge.inspect())"
        )
        let language = try #require(runtime["language"] as? [String: Any])
        #expect(language["loadedLanguages"] as? [String] == ["json"])
        #expect((runtime["engines"] as? [String]) == ["beautiful"])
        let editor = try #require(runtime["editor"] as? [String: Any])
        let selection = try #require(editor["selection"] as? [String: Any])
        #expect(selection["head"] as? Int == 0)
    }

    @Test("Primary link click activates its destination; Command-click reveals source")
    func linkActionsAndCommandEditingShareTheSameSourceRange() async throws {
        let recorder = LinkActionRecorder()
        let fixture = try TextCoordinatorFixture(
            source: "[Browser](https://example.com/a/very/long/path?token=opaque)",
            profile: .markdown,
            fileExtension: "md",
            referenceNavigator: DocumentReferenceNavigator(perform: recorder.record)
        )
        defer { fixture.close() }
        _ = try await waitForSource(fixture.source, in: fixture.webView)

        let primary = try await MermaidDiagramIntegrationHarness.callAsync(
            fixture.webView,
            """
            const link = document.querySelector('.oneview-reference');
            if (!link) throw new Error('Rendered link is missing');
            link.dispatchEvent(new MouseEvent('click', { bubbles: true }));
            return link.textContent;
            """
        )
        #expect(primary == "Browser")
        try await waitUntil("native reference activation") { !recorder.actions.isEmpty }
        guard case let .openExternal(url) = try #require(recorder.actions.first) else {
            Issue.record("Expected external URL action")
            return
        }
        #expect(url.host == "example.com")

        let actionCount = recorder.actions.count
        let head = try await MermaidDiagramIntegrationHarness.callAsync(
            fixture.webView,
            """
            const link = document.querySelector('.oneview-reference');
            link.dispatchEvent(new MouseEvent('click', { bubbles: true, metaKey: true }));
            return String(window.OneViewDocumentBridge.inspect().editor.selection.head);
            """
        )
        #expect(head == "0")
        #expect(recorder.actions.count == actionCount)
    }

    @Test("Caret, IME text, Select All, undo, and redo stay in the one source state")
    func editingCommandsUseTheCanonicalDocumentState() async throws {
        let source = "Первая строка\n\n  indented\n最后一行"
        let insertedText = "Привет世界"
        let edited = "Первая строка\n\(insertedText)\n  indented\n最后一行"
        let document = EditableTextDocument(
            url: temporaryURL(extension: "md"),
            format: .markdown,
            source: source
        )
        let (window, webView) = try await MermaidDiagramIntegrationHarness.hostedWindow(for: document)
        defer { window.orderOut(nil) }
        let textWebView = try #require(webView as? TextDocumentWebView)
        _ = try await waitForSource(source, in: webView)
        let blankOffset = "Первая строка\n".utf16.count
        _ = try await MermaidDiagramIntegrationHarness.callAsync(
            webView,
            """
            window.OneViewDocumentBridge.revealSource(offset);
            return String(window.OneViewDocumentBridge.inspect().editor.selection.head);
            """,
            arguments: ["offset": blankOffset]
        )
        try focusEditor(in: webView)
        try sendKey(insertedText, keyCode: 0, to: webView)
        try await waitUntil("Swift source receives the local edit") {
            document.source == edited
        }
        #expect(try await currentSource(in: webView) == edited)

        #expect(try await perform(textWebView.undoDocumentEdit) == true)
        try await waitUntil("CodeMirror undo") { document.source == source }
        #expect(try await currentSource(in: webView) == source)
        #expect(try await perform(textWebView.redoDocumentEdit) == true)
        try await waitUntil("CodeMirror redo") { document.source == edited }
        #expect(try await currentSource(in: webView) == edited)

        #expect(try await perform(textWebView.selectAllDocumentSource) == true)
        let selected = try await selectionSummary(in: webView)
        #expect(selected == "0:\(edited.utf16.count):\(edited.utf16.count)")
    }

    @Test("A task checkbox edits the canonical Markdown source")
    func taskCheckboxUsesAnEditorTransaction() async throws {
        let source = "# Tasks\n\n- [ ] one\n"
        let checkedSource = "# Tasks\n\n- [x] one\n"
        let document = EditableTextDocument(
            url: temporaryURL(extension: "md"),
            format: .markdown,
            source: source
        )
        let (window, webView) = try await MermaidDiagramIntegrationHarness.hostedWindow(for: document)
        defer { window.orderOut(nil) }
        _ = try await waitForSource(source, in: webView)

        let toggled = try await MermaidDiagramIntegrationHarness.callAsync(
            webView,
            """
            const checkbox = document.querySelector('.oneview-task-checkbox');
            if (!checkbox) throw new Error('Task widget is missing');
            checkbox.click();
            return checkbox.checked ? 'checked' : 'unchecked';
            """
        )
        #expect(toggled == "checked")
        try await waitUntil("task transaction reaches Swift") {
            document.source == checkedSource
        }
        #expect(try await currentSource(in: webView) == checkedSource)
    }

    @Test("Typing above a rendered Mermaid block keeps its live preview widget without re-rendering")
    func typingAboveMermaidDiagramPreservesLiveWidgetAndSkipsRedundantRender() async throws {
        let source = "# Notes\n\nParagraph\n\n```mermaid\nflowchart LR\n A[Start] --> B[Done]\n```\n"
        let document = EditableTextDocument(
            url: temporaryURL(extension: "md"),
            format: .markdown,
            source: source
        )
        let (window, webView) = try await MermaidDiagramIntegrationHarness.hostedWindow(for: document)
        defer { window.orderOut(nil) }
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "initial Mermaid render"
        ) { $0.source == source && $0.engines == ["beautiful"] }

        let before = try await MermaidDiagramIntegrationHarness.callAsync(
            webView,
            """
            const state = window.OneViewDocumentBridge.inspect();
            window.OneViewDocumentBridge.revealSource(0);
            return String(state.renderer.renderCount);
            """
        )
        try focusEditor(in: webView)
        try sendKey("!", keyCode: 0, to: webView)
        let edited = "!# Notes\n\nParagraph\n\n```mermaid\nflowchart LR\n A[Start] --> B[Done]\n```\n"
        try await waitUntil("Swift source receives heading prefix edit") {
            document.source == edited
        }

        let afterImmediate = try await MermaidDiagramIntegrationHarness.callAsync(
            webView,
            """
            const diagram = document.querySelector('.oneview-diagram');
            const svg = diagram?.shadowRoot?.querySelector('svg');
            const state = window.OneViewDocumentBridge.inspect();
            return JSON.stringify({
              hasDiagram: Boolean(diagram && svg),
              renderCount: String(state.renderer.renderCount),
            });
            """
        )
        #expect(afterImmediate == #"{"hasDiagram":true,"renderCount":"\#(before)"}"#)
    }
}
