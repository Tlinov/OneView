import AppKit
import Foundation
@testable import OneView
import SwiftUI
import Testing
import WebKit

extension TextDocumentEditorIntegrationTests {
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

    func editorCount(in webView: WKWebView) async throws -> Int {
        let value = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            "String(document.querySelectorAll('.cm-editor').length)"
        )
        return Int(value) ?? 0
    }

    func diagramCount(in webView: WKWebView) async throws -> Int {
        let value = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            "String(document.querySelectorAll('.oneview-diagram').length)"
        )
        return Int(value) ?? 0
    }

    func currentSource(in webView: WKWebView) async throws -> String {
        try await MermaidDiagramIntegrationHarness.callAsync(
            webView,
            "return window.OneViewDocumentBridge.inspect().source;"
        )
    }

    func selectionSummary(in webView: WKWebView) async throws -> String {
        try await MermaidDiagramIntegrationHarness.callAsync(
            webView,
            """
            const editor = window.OneViewDocumentBridge.inspect().editor;
            return `${editor.selection.from}:${editor.selection.to}:${editor.sourceLength}`;
            """
        )
    }

    func focusEditor(in webView: WKWebView) throws {
        guard let window = webView.window else {
            throw TextDocumentEditorTestError.missingWindow
        }
        NativeTestApplication.order(window, asKey: true)
        window.makeFirstResponder(webView)
    }

    func perform(
        _ command: (@escaping @MainActor (Bool) -> Void) -> Void
    ) async throws -> Bool {
        await withCheckedContinuation { continuation in
            command { continuation.resume(returning: $0) }
        }
    }

    func sendKey(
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

    func jsonObject(in webView: WKWebView, script: String) async throws -> [String: Any] {
        let json = try await MermaidDiagramIntegrationHarness.evaluate(webView, script)
        let data = try #require(json.data(using: .utf8))
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func temporaryURL(extension: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-text-switch-\(UUID().uuidString).\(`extension`)")
    }

    func makeWindow(controller: NSViewController) -> NSWindow {
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 760, height: 620),
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.contentViewController = controller
        NativeTestApplication.order(window)
        return window
    }

    func waitForWebView(in root: NSView) async throws -> WKWebView {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(3))
        while clock.now < deadline {
            root.layoutSubtreeIfNeeded()
            if let webView = findWebView(in: root) { return webView }
            try await Task.sleep(for: .milliseconds(20))
        }
        return try #require(findWebView(in: root))
    }

    func findWebView(in root: NSView) -> WKWebView? {
        if let webView = root as? WKWebView { return webView }
        return root.subviews.lazy.compactMap(findWebView).first
    }

    func waitUntil(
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

    func onePixelPNG() throws -> Data {
        try #require(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIHWP4z8DwHwAFgAI/ScLqWQAAAABJRU5ErkJggg=="))
    }
}

enum TextDocumentEditorTestError: Error {
    case missingWindow
}
