import AppKit
import Foundation
@testable import Imagen
import Testing
import WebKit

@Suite(.serialized)
struct MarkdownSelectionIntegrationTests {
    @MainActor
    @Test("A first drag selects rendered text across Markdown blocks")
    func firstDragSelectsAcrossBlocksBeforeEditingBegins() async throws {
        let source = "First paragraph.\n\nSecond paragraph."
        let document = EditableTextDocument(
            url: FileManager.default.temporaryDirectory
                .appendingPathComponent("imagen-range-selection-\(UUID().uuidString).md"),
            format: .markdown,
            source: source
        )
        let (window, webView) = try await MermaidDiagramIntegrationHarness.hostedWindow(for: document)
        defer { window.orderOut(nil) }
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "rendered Markdown range selection"
        ) { $0.source == source }
        let selectionPolicy = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            """
            (() => {
              const block = document.querySelector('.imagen-block');
              const shellSelection = getComputedStyle(block).webkitUserSelect;
              const contentSelection = getComputedStyle(block.firstElementChild).webkitUserSelect;
              return `${shellSelection}:${contentSelection}`;
            })()
            """
        )
        #expect(selectionPolicy == "none:text")
        let first = try await blockTextRect(0, in: webView)
        let second = try await blockTextRect(1, in: webView)

        try drag(
            from: CGPoint(x: first.minX + 2, y: first.midY),
            to: CGPoint(x: second.maxX - 2, y: second.midY),
            window: window,
            webView: webView
        )
        try await Task.sleep(for: .milliseconds(40))
        let selection = try await renderedSelection(in: webView)
        #expect(!selection.collapsed)
        #expect(selection.text.contains("paragraph."))
        #expect(selection.text.contains("Second"))
        #expect(selection.editorStatus == "idle")
    }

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
        let rendered = try await MermaidDiagramIntegrationHarness.callAsync(
            webView,
            """
            await window.ImagenDocumentBridge.setEditingEnabled(false);
            return document.querySelector('#document').innerText.trim();
            """
        )
        #expect(rendered == "Replacement")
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

    @MainActor
    private func blockTextRect(_ index: Int, in webView: WKWebView) async throws -> CGRect {
        let json = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            """
            JSON.stringify(document.querySelector(
              '.imagen-block[data-block-index="\(index)"] > :first-child'
            ).getBoundingClientRect().toJSON())
            """
        )
        let object = try #require(
            try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Double]
        )
        return try CGRect(
            x: #require(object["x"]),
            y: #require(object["y"]),
            width: #require(object["width"]),
            height: #require(object["height"])
        )
    }

    @MainActor
    private func renderedSelection(in webView: WKWebView) async throws -> RenderedSelection {
        let json = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            """
            JSON.stringify({
              text: window.getSelection()?.toString() || '',
              collapsed: window.getSelection()?.isCollapsed ?? true,
              editorStatus: window.ImagenDocumentBridge.inspect().editor.status
            })
            """
        )
        let object = try #require(
            try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
        )
        return try RenderedSelection(
            text: #require(object["text"] as? String),
            collapsed: #require(object["collapsed"] as? Bool),
            editorStatus: #require(object["editorStatus"] as? String)
        )
    }

    @MainActor
    private func drag(
        from start: CGPoint,
        to end: CGPoint,
        window: NSWindow,
        webView: WKWebView
    ) throws {
        let start = windowPoint(from: start, in: webView)
        let end = windowPoint(from: end, in: webView)
        try sendMouseEvent(.leftMouseDown, at: start, pressure: 1, window: window, webView: webView)
        try sendMouseEvent(.leftMouseDragged, at: end, pressure: 1, window: window, webView: webView)
        try sendMouseEvent(.leftMouseUp, at: end, pressure: 0, window: window, webView: webView)
    }

    @MainActor
    private func sendMouseEvent(
        _ type: NSEvent.EventType,
        at location: CGPoint,
        pressure: Float,
        window: NSWindow,
        webView: WKWebView
    ) throws {
        let event = try #require(NSEvent.mouseEvent(
            with: type,
            location: location,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: pressure
        ))
        switch type {
        case .leftMouseDown: webView.mouseDown(with: event)
        case .leftMouseDragged: webView.mouseDragged(with: event)
        default: webView.mouseUp(with: event)
        }
    }

    @MainActor
    private func windowPoint(from clientPoint: CGPoint, in webView: WKWebView) -> CGPoint {
        let viewPoint = CGPoint(
            x: clientPoint.x,
            y: webView.isFlipped ? clientPoint.y : webView.bounds.height - clientPoint.y
        )
        return webView.convert(viewPoint, to: nil)
    }
}

private struct RenderedSelection {
    let text: String
    let collapsed: Bool
    let editorStatus: String
}
