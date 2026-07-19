import AppKit
import Foundation
@testable import Imagen
import Testing
import WebKit

@Suite(.serialized)
struct MarkdownEditingInteractionTests {
    @MainActor
    @Test("An active Markdown editor keeps native caret ownership")
    func repeatedClicksMoveTheCaretWithoutLeavingEditing() async throws {
        let source = "This is a long editable sentence that accepts repeated clicks naturally."
        let document = EditableTextDocument(
            url: FileManager.default.temporaryDirectory
                .appendingPathComponent("imagen-caret-edit-\(UUID().uuidString).md"),
            format: .markdown,
            source: source
        )
        let (window, webView) = try await MermaidDiagramIntegrationHarness.hostedWindow(for: document)
        defer { window.orderOut(nil) }
        resize(window, to: NSSize(width: 860, height: 620))
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "Markdown caret interaction"
        ) { $0.source == source }
        _ = try await MermaidDiagramIntegrationHarness.beginEditing(webView, blockIndex: 0, selectionOffset: 0)
        let editorRect = try await elementRect(".imagen-block-editor", in: webView)

        let firstPosition = try await clickEditor(
            at: 0.15,
            editorRect: editorRect,
            window: window,
            webView: webView
        )
        let secondPosition = try await clickEditor(
            at: 0.75,
            editorRect: editorRect,
            window: window,
            webView: webView
        )

        #expect(firstPosition > 0)
        #expect(secondPosition > firstPosition)
        #expect(try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            "window.ImagenDocumentBridge.inspect().editor.status"
        ) == "editing")
    }

    @MainActor
    @Test("Browser input and undo keep hidden Markdown syntax intact")
    func browserInputAndUndoPreserveFormattedSource() async throws {
        let source = "**bold**"
        let document = EditableTextDocument(
            url: FileManager.default.temporaryDirectory
                .appendingPathComponent("imagen-atomic-markers-\(UUID().uuidString).md"),
            format: .markdown,
            source: source
        )
        let (window, webView) = try await MermaidDiagramIntegrationHarness.hostedWindow(for: document)
        defer { window.orderOut(nil) }
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "atomic Markdown markers"
        ) { $0.source == source }
        _ = try await MermaidDiagramIntegrationHarness.beginEditing(webView, blockIndex: 0, selectionOffset: 6)
        let inputClient = try #require(window.firstResponder as? NSTextInputClient)
        inputClient.insertText(
            "X",
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        try await Task.sleep(for: .milliseconds(30))
        let caret = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            "String(document.querySelector('.imagen-block-editor')?.selectionStart ?? -1)"
        )
        #expect(caret == "7")
        try await waitUntil { document.source == "**boldX**" }
        let undoEvent = try keyEvent("z", keyCode: 6, modifiers: .command, in: webView)
        #expect(webView.performKeyEquivalent(with: undoEvent))
        try await waitUntil { document.source == source }
    }

    @MainActor
    @Test("Native caret movement and deletion skip hidden Markdown markers")
    func nativeEditingCommandsOperateOnVisibleFormattedText() async throws {
        let source = "**bold**"
        let document = EditableTextDocument(
            url: FileManager.default.temporaryDirectory
                .appendingPathComponent("imagen-native-markers-\(UUID().uuidString).md"),
            format: .markdown,
            source: source
        )
        let (window, webView) = try await MermaidDiagramIntegrationHarness.hostedWindow(for: document)
        defer { window.orderOut(nil) }
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "native Markdown marker commands"
        ) { $0.source == source }
        _ = try await MermaidDiagramIntegrationHarness.beginEditing(webView, blockIndex: 0, selectionOffset: 8)

        let left = try keyEvent("\u{F702}", keyCode: 123, in: webView)
        #expect(webView.performKeyEquivalent(with: left))
        try await Task.sleep(for: .milliseconds(30))
        let caret = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            "String(document.querySelector('.imagen-block-editor')?.selectionStart ?? -1)"
        )
        #expect(caret == "6")
        let delete = try keyEvent("\u{7F}", keyCode: 51, in: webView)
        #expect(webView.performKeyEquivalent(with: delete))
        try await waitUntil { document.source == "**bol**" }
    }

    @MainActor
    @Test("Leading indentation remains a real editable source range")
    func leadingIndentationAcceptsTheCaretAndBackspace() async throws {
        let source = "  - indented item"
        let document = EditableTextDocument(
            url: FileManager.default.temporaryDirectory
                .appendingPathComponent("imagen-editable-indent-\(UUID().uuidString).md"),
            format: .markdown,
            source: source
        )
        let (window, webView) = try await MermaidDiagramIntegrationHarness.hostedWindow(for: document)
        defer { window.orderOut(nil) }
        resize(window, to: NSSize(width: 860, height: 620))
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "editable Markdown indentation"
        ) { $0.source == source }
        _ = try await MermaidDiagramIntegrationHarness.beginEditing(webView, blockIndex: 0, selectionOffset: 0)

        let indentationRect = try await firstLineTextRect(from: 1, to: 2, in: webView)
        try click(
            at: CGPoint(x: indentationRect.maxX - 0.5, y: indentationRect.midY),
            window: window,
            webView: webView
        )
        try await Task.sleep(for: .milliseconds(30))

        let caret = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            "String(document.querySelector('.imagen-block-editor')?.selectionStart ?? -1)"
        )
        #expect(caret == "2")
        let delete = try keyEvent("\u{7F}", keyCode: 51, in: webView)
        #expect(webView.performKeyEquivalent(with: delete))
        try await waitUntil { document.source == "- indented item" }
    }

    @MainActor
    @Test("Clicking another Markdown block transfers the live editor without Escape")
    func crossBlockClickTransfersCaretAndKeepsTheFirstEdit() async throws {
        let source = "First paragraph.\n\nSecond **paragraph**."
        let expected = "First! paragraph.\n\nSecond **paragraph**."
        let document = EditableTextDocument(
            url: FileManager.default.temporaryDirectory
                .appendingPathComponent("imagen-cross-block-\(UUID().uuidString).md"),
            format: .markdown,
            source: source
        )
        let (window, webView) = try await MermaidDiagramIntegrationHarness.hostedWindow(for: document)
        defer { window.orderOut(nil) }
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "cross-block Markdown editing"
        ) { $0.source == source }
        _ = try await MermaidDiagramIntegrationHarness.beginEditing(webView, blockIndex: 0, selectionOffset: 5)
        let inputClient = try #require(window.firstResponder as? NSTextInputClient)
        inputClient.insertText("!", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await waitUntil { document.source == expected }

        _ = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            """
            (() => {
              const block = document.querySelector('.imagen-block[data-block-index="1"]');
              const bounds = block.getBoundingClientRect();
              block.dispatchEvent(new PointerEvent('pointerdown', {
                bubbles: true,
                button: 0,
                clientX: bounds.left + 40,
                clientY: bounds.top + bounds.height / 2
              }));
              return 'clicked';
            })()
            """
        )
        try await Task.sleep(for: .milliseconds(30))
        let activeBlock = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            "String(window.ImagenDocumentBridge.inspect().editor.blockIndex ?? -1)"
        )
        #expect(activeBlock == "1")
        #expect(document.source == expected)
    }

    @MainActor
    @Test("Native paste, Command-Z, and IME composition update the same source-backed editor")
    func nativeInputLifecyclesShareOneCanonicalSource() async throws {
        let source = "Start end"
        let document = EditableTextDocument(
            url: FileManager.default.temporaryDirectory
                .appendingPathComponent("imagen-native-input-\(UUID().uuidString).md"),
            format: .markdown,
            source: source
        )
        let (window, webView) = try await MermaidDiagramIntegrationHarness.hostedWindow(for: document)
        defer { window.orderOut(nil) }
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "native Markdown input"
        ) { $0.source == source }
        _ = try await MermaidDiagramIntegrationHarness.beginEditing(webView, blockIndex: 0, selectionOffset: 6)

        let pasteboard = NSPasteboard.general
        let pasteboardSnapshot = PasteboardSnapshot(pasteboard)
        defer { pasteboardSnapshot.restore(to: pasteboard) }
        pasteboard.clearContents()
        pasteboard.setString("pasted ", forType: .string)
        #expect(webView.tryToPerform(#selector(NSText.paste(_:)), with: nil))
        try await waitUntil { document.source == "Start pasted end" }

        let undoEvent = try keyEvent("z", keyCode: 6, modifiers: .command, in: webView)
        #expect(webView.performKeyEquivalent(with: undoEvent))
        try await waitUntil { document.source == source }

        _ = try await MermaidDiagramIntegrationHarness.beginEditing(webView, blockIndex: 0, selectionOffset: 6)
        let inputClient = try #require(window.firstResponder as? NSTextInputClient)
        let replacement = NSRange(location: NSNotFound, length: 0)
        inputClient.setMarkedText("世", selectedRange: NSRange(location: 1, length: 0), replacementRange: replacement)
        inputClient.setMarkedText("世界", selectedRange: NSRange(location: 2, length: 0), replacementRange: replacement)
        inputClient.unmarkText()
        try await waitUntil { document.source == "Start 世界end" }
    }
}

private extension MarkdownEditingInteractionTests {
    @MainActor
    func clickEditor(
        at horizontalFraction: CGFloat,
        editorRect: CGRect,
        window: NSWindow,
        webView: WKWebView
    ) async throws -> Int {
        let clientPoint = CGPoint(
            x: editorRect.minX + editorRect.width * horizontalFraction,
            y: editorRect.midY
        )
        try click(at: clientPoint, window: window, webView: webView)
        try await Task.sleep(for: .milliseconds(30))
        let position = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            "String(document.querySelector('.imagen-block-editor')?.selectionStart ?? -1)"
        )
        return Int(position) ?? -1
    }

    @MainActor
    func click(
        at clientPoint: CGPoint,
        window: NSWindow,
        webView: WKWebView
    ) throws {
        let viewPoint = CGPoint(
            x: clientPoint.x,
            y: webView.isFlipped ? clientPoint.y : webView.bounds.height - clientPoint.y
        )
        let windowPoint = webView.convert(viewPoint, to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(NSEvent.mouseEvent(
                with: type,
                location: windowPoint,
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 1,
                clickCount: 1,
                pressure: type == .leftMouseDown ? 1 : 0
            ))
            if type == .leftMouseDown {
                webView.mouseDown(with: event)
            } else {
                webView.mouseUp(with: event)
            }
        }
    }

    @MainActor
    func elementRect(_ selector: String, in webView: WKWebView) async throws -> CGRect {
        let json = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            "JSON.stringify(document.querySelector('\(selector)').getBoundingClientRect().toJSON())"
        )
        return try rect(from: json)
    }

    @MainActor
    func firstLineTextRect(
        from startOffset: Int,
        to endOffset: Int,
        in webView: WKWebView
    ) async throws -> CGRect {
        let json = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            """
            (() => {
              const line = document.querySelector('.cm-line');
              const text = document.createTreeWalker(line, NodeFilter.SHOW_TEXT).nextNode();
              const range = document.createRange();
              range.setStart(text, \(startOffset));
              range.setEnd(text, \(endOffset));
              return JSON.stringify(range.getBoundingClientRect().toJSON());
            })()
            """
        )
        return try rect(from: json)
    }

    func rect(from json: String) throws -> CGRect {
        let object = try #require(try JSONSerialization.jsonObject(
            with: Data(json.utf8)
        ) as? [String: Double])
        return try CGRect(
            x: #require(object["x"]),
            y: #require(object["y"]),
            width: #require(object["width"]),
            height: #require(object["height"])
        )
    }

    @MainActor
    func resize(_ window: NSWindow, to size: NSSize) {
        window.setContentSize(size)
        window.contentView?.layoutSubtreeIfNeeded()
    }

    @MainActor
    func keyEvent(
        _ characters: String,
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags = [],
        in webView: WKWebView
    ) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: webView.window?.windowNumber ?? 0,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: keyCode
        ))
    }

    @MainActor
    func waitUntil(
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

private struct PasteboardSnapshot: @unchecked Sendable {
    private let items: [[NSPasteboard.PasteboardType: Data]]

    init(_ pasteboard: NSPasteboard) {
        items = (pasteboard.pasteboardItems ?? []).map { item in
            Dictionary(uniqueKeysWithValues: item.types.compactMap { type in
                item.data(forType: type).map { (type, $0) }
            })
        }
    }

    @MainActor
    func restore(to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        let restoredItems = items.map { values -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (type, data) in values {
                item.setData(data, forType: type)
            }
            return item
        }
        if !restoredItems.isEmpty {
            pasteboard.writeObjects(restoredItems)
        }
    }
}
