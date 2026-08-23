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
}

extension TextDocumentEditorIntegrationTests {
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

private extension TextDocumentEditorIntegrationTests {
    var completeMarkdownSource: String {
        """
        # Единый документ

        Обычный **абзац** с *акцентом* и [Browser](https://example.com/very/long/path?token=opaque).

          - вложенный пункт
        - [ ] задача

        | Имя | Значение |
        | --- | --- |
        | Один | 1 |

        ```swift
        let greeting = "Привет, 世界"
        ```

        ![Pixel](pixel.png)

        ```mermaid
        flowchart LR
          A[Начало] --> B[Готово]
        ```
        """
    }

    func verifyCompleteMarkdownStructure(
        _ state: MermaidIntegrationState,
        in webView: WKWebView
    ) async throws {
        let structure = try await jsonObject(in: webView, script: """
        JSON.stringify({
          editors: document.querySelectorAll('.cm-editor').length,
          headings: document.querySelectorAll('.oneview-heading').length,
          tasks: document.querySelectorAll('.oneview-task-checkbox').length,
          tables: document.querySelectorAll('.oneview-table-widget').length,
          codeLines: document.querySelectorAll('.oneview-code-line').length,
          images: document.querySelectorAll('.oneview-image-widget img').length,
          imageSource: document.querySelector('.oneview-image-widget img')?.src || ''
        })
        """)
        #expect(structure["editors"] as? Int == 1)
        #expect((structure["headings"] as? Int ?? 0) >= 1)
        #expect(structure["tasks"] as? Int == 1)
        #expect(structure["tables"] as? Int == 1)
        #expect((structure["codeLines"] as? Int ?? 0) >= 3)
        #expect(structure["images"] as? Int == 1)
        #expect(state.diagrams.count == 1)
        #expect(state.diagrams[0].hasShadowRoot)
        #expect((structure["imageSource"] as? String)?.hasPrefix("oneview-document:") == true)
    }

    func verifyRepeatedCaretMovesKeepOneEditor(
        source: String,
        in webView: WKWebView
    ) async throws {
        let firstLineEnd = source.firstIndex(of: "\n").map {
            source.distance(from: source.startIndex, to: $0) + 1
        } ?? 0
        let indentedLine = source.range(of: "  -").map {
            source.distance(from: source.startIndex, to: $0.lowerBound) + 1
        } ?? 0
        let offsets = [0, firstLineEnd, indentedLine]
        for index in 0 ..< 50 {
            let offset = offsets[index % offsets.count]
            let head = try await MermaidDiagramIntegrationHarness.callAsync(
                webView,
                """
                window.OneViewDocumentBridge.revealSource(offset);
                return String(window.OneViewDocumentBridge.inspect().editor.selection.head);
                """,
                arguments: ["offset": offset]
            )
            #expect(head == String(offset))
        }
        #expect(try await editorCount(in: webView) == 1)
    }

    func waitForSource(_ source: String, in webView: WKWebView) async throws -> MermaidIntegrationState {
        try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "text source \(source.prefix(24))"
        ) {
            $0.source == source && !$0.pending
        }
    }

    private func editorCount(in webView: WKWebView) async throws -> Int {
        let value = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            "String(document.querySelectorAll('.cm-editor').length)"
        )
        return Int(value) ?? 0
    }

    private func diagramCount(in webView: WKWebView) async throws -> Int {
        let value = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            "String(document.querySelectorAll('.oneview-diagram').length)"
        )
        return Int(value) ?? 0
    }

    private func currentSource(in webView: WKWebView) async throws -> String {
        try await MermaidDiagramIntegrationHarness.callAsync(
            webView,
            "return window.OneViewDocumentBridge.inspect().source;"
        )
    }

    private func selectionSummary(in webView: WKWebView) async throws -> String {
        try await MermaidDiagramIntegrationHarness.callAsync(
            webView,
            """
            const editor = window.OneViewDocumentBridge.inspect().editor;
            return `${editor.selection.from}:${editor.selection.to}:${editor.sourceLength}`;
            """
        )
    }

    private func focusEditor(in webView: WKWebView) throws {
        guard let window = webView.window else {
            throw TextDocumentEditorTestError.missingWindow
        }
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(webView)
    }

    private func perform(
        _ command: (@escaping @MainActor (Bool) -> Void) -> Void
    ) async throws -> Bool {
        await withCheckedContinuation { continuation in
            command { continuation.resume(returning: $0) }
        }
    }

    private func sendKey(
        _ characters: String,
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags = [],
        to webView: WKWebView
    ) throws {
        guard let window = webView.window else {
            throw TextDocumentEditorTestError.missingWindow
        }
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters.lowercased(),
            isARepeat: false,
            keyCode: keyCode
        ))
        if !modifiers.contains(.command) || !webView.performKeyEquivalent(with: event) {
            webView.keyDown(with: event)
        }
    }

    private func jsonObject(in webView: WKWebView, script: String) async throws -> [String: Any] {
        let json = try await MermaidDiagramIntegrationHarness.evaluate(webView, script)
        let data = try #require(json.data(using: .utf8))
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func temporaryURL(extension: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-text-switch-\(UUID().uuidString).\(`extension`)")
    }

    private func makeWindow(controller: NSViewController) -> NSWindow {
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 760, height: 620),
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.contentViewController = controller
        window.orderFrontRegardless()
        return window
    }

    private func waitForWebView(in root: NSView) async throws -> WKWebView {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(3))
        while clock.now < deadline {
            root.layoutSubtreeIfNeeded()
            if let webView = findWebView(in: root) { return webView }
            try await Task.sleep(for: .milliseconds(20))
        }
        return try #require(findWebView(in: root))
    }

    private func findWebView(in root: NSView) -> WKWebView? {
        if let webView = root as? WKWebView { return webView }
        return root.subviews.lazy.compactMap(findWebView).first
    }

    private func waitUntil(
        _ description: String,
        timeout: Duration = .seconds(3),
        condition: () -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("Timed out waiting for \(description)")
    }

    private func onePixelPNG() throws -> Data {
        try #require(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIHWP4z8DwHwAFgAI/ScLqWQAAAABJRU5ErkJggg=="))
    }
}

private enum TextDocumentEditorTestError: Error {
    case missingWindow
}
