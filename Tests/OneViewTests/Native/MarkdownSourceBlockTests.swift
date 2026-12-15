import AppKit
@testable import OneView
import Testing
import WebKit

extension TextDocumentEditorIntegrationTests {
    @Test("The caret reveals one complete authored Markdown block and Escape restores its preview", .requiresDesktop)
    func revealsTheWholeSourceBlock() async throws {
        let paragraph = "Сначала **жирный**, потом [ссылка](relative.md).\nПродолжение с [[Цель|подпись]] и `кодом`."
        let quote = "> Цитата с **акцентом**\n> и *продолжение*."
        let task = "- [ ] Своя **задача**"
        let sibling = "- [x] Соседний *пункт*"
        let fence = "```swift\nlet name = \"**текст**\"\n```"
        let source = [paragraph, quote, task + "\n" + sibling, fence].joined(separator: "\n\n")
        let document = EditableTextDocument(url: temporaryURL(extension: "md"), format: .markdown, source: source)
        let (window, web) = try await MermaidDiagramIntegrationHarness.hostedWindow(for: document)
        defer { window.orderOut(nil) }
        _ = try await waitForSource(source, in: web)
        try await NativeTestApplication.withInputFocus(in: window) {
            try focusEditor(in: web)
            try await checkBlock(paragraph, at: "Сначала", in: web)
            try sendKey("\u{F703}", keyCode: 124, modifiers: .shift, to: web)
            let selection = try await MermaidDiagramIntegrationHarness.callAsync(web, """
            return OneViewDocumentBridge.inspect().editor.selectedText;
            """)
            #expect(selection == "С")
            #expect(try await visibleSource(in: web) == paragraph)
            try await checkBlock(quote, at: "продолжение", in: web)
            try await checkBlock(task, at: "Своя", in: web)
            let checked = try await MermaidDiagramIntegrationHarness.callAsync(web, """
            return String(document.querySelectorAll('.oneview-task-checkbox:checked').length);
            """)
            #expect(checked == "1")
            try await checkBlock(fence, at: "let name", in: web)
            try sendKey("\u{1B}", keyCode: 53, to: web)
            let editor = try #require(web as? TextDocumentWebView)
            try await waitUntil("Escape leaves the source block") { !editor.isEditingDocument }
            #expect(try await visibleSource(in: web).isEmpty)
        }
        #expect(document.source == source)
        #expect(!document.isModified)
    }

    private func checkBlock(_ expected: String, at phrase: String, in web: WKWebView) async throws {
        _ = try await MermaidDiagramIntegrationHarness.callAsync(web, """
        const bridge = OneViewDocumentBridge;
        bridge.revealSource(bridge.inspect().source.indexOf(phrase));
        return 'ok';
        """, arguments: ["phrase": phrase])
        #expect(try await visibleSource(in: web) == expected)
    }

    private func visibleSource(in web: WKWebView) async throws -> String {
        try await MermaidDiagramIntegrationHarness.callAsync(web, """
        const lines = [...document.querySelectorAll('.oneview-source-block')];
        return lines.filter(line => line.getBoundingClientRect().height > 0).map(line => line.innerText).join('\\n');
        """)
    }
}
