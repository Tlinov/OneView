import AppKit
@testable import OneView
import Testing
import WebKit

extension TextDocumentEditorIntegrationTests {
    @Test("Text selection paints only glyph runs and copies original line endings", .requiresDesktop)
    func selectionLeavesPageMarginsClear() async throws {
        let source = "Первая строка\r\nA 🙂 e\u{301}\n\n" + String(repeating: "עברית текст ", count: 14) + "\rКонец"
        let doc = EditableTextDocument(url: temporaryURL(extension: "txt"), format: .source(.plain), source: source)
        let (window, web) = try await MermaidDiagramIntegrationHarness.hostedWindow(for: doc)
        defer { window.orderOut(nil) }
        window.setContentSize(CGSize(width: 740, height: 520))
        window.contentView?.layoutSubtreeIfNeeded()
        let editor = try #require(web as? TextDocumentWebView)
        try await waitUntil("sized reading viewport is settled") { editor.isDocumentViewportSettled }
        try await NativeTestApplication.withInputFocus(in: window) {
            _ = window.makeFirstResponder(web)
            _ = try await MermaidDiagramIntegrationHarness.callAsync(web, """
            const s=document.createElement('style');
            s.textContent='::highlight(oneview-selected-text){background:rgb(0,255,0)!important}';
            document.head.append(s); OneViewDocumentBridge.selectAll(); return 'ok';
            """)
            try await Task.sleep(for: .milliseconds(100))
            let image = try await web.takeSnapshot(configuration: nil)
            let bitmap = try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
            func greenCount(at column: Int) -> Int {
                (0 ..< bitmap.pixelsHigh).count(where: { row in
                    guard let color = bitmap.colorAt(x: column, y: row)?.usingColorSpace(.sRGB) else { return false }
                    return color.alphaComponent > 0.8 && color.greenComponent > 0.85
                        && color.redComponent < 0.25 && color.blueComponent < 0.25
                })
            }
            #expect(greenCount(at: 10) == 0)
            #expect(greenCount(at: bitmap.pixelsWide - 10) == 0)
            #expect(greenCount(at: bitmap.pixelsWide / 4) > 0)
            #expect(NSApp.sendAction(#selector(NSText.copy(_:)), to: window.firstResponder, from: nil))
            try await waitUntil("exact source including mixed line endings reaches clipboard") {
                NSPasteboard.general.string(forType: .string)?.utf8.elementsEqual(source.utf8) == true
            }
        }
    }
}
