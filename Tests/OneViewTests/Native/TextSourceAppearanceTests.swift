import AppKit
@testable import OneView
import Testing
import WebKit

extension TextDocumentEditorIntegrationTests {
    @Test(.requiresDesktop) func sourcePaintsOnlyTheCaretRowOfAWrappedParagraph() async throws {
        let source = "Заголовок\n" + String(repeating: "Длинный абзац с переносами. ", count: 50)
        let doc = EditableTextDocument(url: temporaryURL(extension: "txt"), format: .source(.plain), source: source)
        let (window, web) = try await MermaidDiagramIntegrationHarness.hostedWindow(for: doc)
        defer { window.orderOut(nil) }
        window.setContentSize(CGSize(width: 944, height: 600))
        window.contentView?.layoutSubtreeIfNeeded()
        let editor = try #require(web as? TextDocumentWebView)
        try await waitUntil("source viewport is settled") { editor.isDocumentViewportSettled }
        try await NativeTestApplication.withInputFocus(in: window) {
            _ = window.makeFirstResponder(web)
            let geometry = try await MermaidDiagramIntegrationHarness.callAsync(web, """
            const bridge = OneViewDocumentBridge;
            await bridge.setDocumentView('source', bridge.activeDocumentID());
            bridge.revealSource(370);
            const frame = () => new Promise(requestAnimationFrame);
            for (let i = 0; i < 20 && !document.querySelector('.oneview-source-row'); i++) await frame();
            await frame();
            const content = document.querySelector('.cm-content'), line = content.lastElementChild;
            const row = document.querySelector('.oneview-source-row').getBoundingClientRect();
            const caret = document.querySelector('.cm-cursor-primary').getBoundingClientRect();
            const gutter = getComputedStyle(document.querySelector('.cm-gutters'));
            const type = getComputedStyle(content), canvas = document.createElement('canvas').getContext('2d');
            canvas.font = type.fontSize + ' ' + type.fontFamily;
            return JSON.stringify({columns:line.clientWidth / canvas.measureText('0').width,
              size:parseFloat(type.fontSize), height:row.height, y:row.top + row.height/2,
              middle:Math.abs(row.top+row.height/2 - caret.top-caret.height/2), paragraph:line.clientHeight,
              continuous: Number(gutter.backgroundColor === getComputedStyle(document.documentElement).backgroundColor
                && parseFloat(gutter.borderRightWidth) === 0)});
            """)
            let metrics = try JSONDecoder().decode([String: Double].self, from: Data(geometry.utf8))
            #expect(try (90 ... 100).contains(#require(metrics["columns"])))
            #expect(metrics["size"] == 15 && metrics["height"] == 20)
            #expect(try #require(metrics["middle"]) <= 1)
            #expect(try #require(metrics["paragraph"]) > 100)
            #expect(metrics["continuous"] == 1)
            try await checkPaintedRow(in: web, center: #require(metrics["y"]))
            let cleared = try await MermaidDiagramIntegrationHarness.callAsync(web, """
            OneViewDocumentBridge.selectAll();
            await new Promise(requestAnimationFrame); await new Promise(requestAnimationFrame);
            return String(!document.querySelector('.oneview-source-row'));
            """)
            #expect(cleared == "true")
        }
        #expect(doc.source == source)
    }

    private func checkPaintedRow(in web: WKWebView, center: CGFloat) async throws {
        let configuration = WKSnapshotConfiguration()
        configuration.rect = CGRect(x: web.bounds.width - 6, y: center - 20, width: 2, height: 40)
        let image = try await web.takeSnapshot(configuration: configuration)
        let bitmap = try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        func red(at row: Int) throws -> CGFloat {
            let color = try #require(bitmap.colorAt(x: 1, y: row)?.usingColorSpace(.sRGB))
            #expect(color.alphaComponent > 0.99)
            return color.redComponent
        }
        let before = try red(at: 1), active = try red(at: bitmap.pixelsHigh / 2)
        #expect(active > before + 0.03)
        #expect(try abs(red(at: bitmap.pixelsHigh - 2) - before) < 0.01)
    }
}
