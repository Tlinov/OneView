import AppKit
import Foundation
@testable import Imagen
import Testing
import WebKit

@Suite(.serialized)
struct MarkdownEditingPresentationTests {
    @MainActor
    @Test("In-place Markdown editing preserves the formatted block geometry")
    func editingDoesNotMoveTheDocument() async throws {
        let fixtures = [
            "## Stable heading",
            "## Stable heading\nBody",
            "- First item\n- Second item",
            "> Stable quotation",
        ]

        for source in fixtures {
            let document = EditableTextDocument(
                url: FileManager.default.temporaryDirectory
                    .appendingPathComponent("imagen-stable-edit-\(UUID().uuidString).md"),
                format: .markdown,
                source: source
            )
            let (window, webView) = try await MermaidDiagramIntegrationHarness.hostedWindow(for: document)
            resize(window, to: NSSize(width: 860, height: 620))
            _ = try await MermaidDiagramIntegrationHarness.waitForState(
                webView,
                description: "stable Markdown block"
            ) { $0.source == source }

            let geometry = try await editGeometry(in: webView)
            #expect(abs(geometry.afterScrollY - geometry.beforeScrollY) < 0.5)
            #expect(abs(geometry.afterX - geometry.beforeX) < 0.5)
            #expect(abs(geometry.afterY - geometry.beforeY) < 0.5)
            #expect(abs(geometry.afterWidth - geometry.beforeWidth) < 0.5)
            #expect(abs(geometry.afterHeight - geometry.beforeHeight) < 1)
            if source.hasPrefix("-") {
                #expect(abs(geometry.afterPaddingLeft - geometry.beforePaddingLeft) < 0.5)
            }
            window.orderOut(nil)
        }
    }

    @MainActor
    @Test("Live projection keeps rich Markdown formatted with editable line structure")
    func richProjectionUsesRenderedTypographyAndSemanticMarkers() async throws {
        let source = """
        ## Rich **bold** *emphasis* [direct](https://example.com) [reference][ref] `code`

        - First
        - Second

        1. One
        2. Two

        > Quotation

        [ref]: https://example.com
        """
        let document = EditableTextDocument(
            url: FileManager.default.temporaryDirectory
                .appendingPathComponent("imagen-rich-projection-\(UUID().uuidString).md"),
            format: .markdown,
            source: source
        )
        let (window, webView) = try await MermaidDiagramIntegrationHarness.hostedWindow(for: document)
        defer { window.orderOut(nil) }
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "rich Markdown projection"
        ) { $0.source == source }

        let heading = try await projectionSnapshot(blockType: "heading", in: webView)
        #expect(heading.visibleText == "Rich bold emphasis direct reference code")
        #expect(heading.rawSource.contains("**bold**"))
        #expect(heading.strongCount == 1)
        #expect(heading.emphasisCount == 1)
        #expect(heading.linkCount == 2)
        #expect(heading.codeCount == 1)
        #expect(abs(heading.fontSize - 28) < 0.5)
        #expect(heading.fontWeight >= 700)
        #expect(abs(heading.lineHeight - 32.2) < 0.8)

        let lists = try await listProjectionSnapshots(in: webView)
        try #require(lists.count == 2)
        #expect(lists[0].visibleText == "- First\n- Second")
        #expect(lists[0].markerCount == 2)
        #expect(lists[1].visibleText == "1. One\n2. Two")
        #expect(lists[1].markerCount == 2)
        #expect(lists[1].orderedMarkerCount == 2)

        let quote = try await projectionSnapshot(blockType: "blockquote", in: webView)
        #expect(quote.visibleText == "> Quotation")
        #expect(quote.rawSource == "> Quotation")
    }

    @MainActor
    @Test("Long Markdown wraps and grows without an inner editor viewport")
    func longLinesWrapAndNewLinesGrowTheDocument() async throws {
        let source = Array(repeating: "A deliberately long rendered sentence", count: 18).joined(separator: " ")
        let document = EditableTextDocument(
            url: FileManager.default.temporaryDirectory
                .appendingPathComponent("imagen-wrapping-edit-\(UUID().uuidString).md"),
            format: .markdown,
            source: source
        )
        let (window, webView) = try await MermaidDiagramIntegrationHarness.hostedWindow(for: document)
        defer { window.orderOut(nil) }
        resize(window, to: NSSize(width: 520, height: 620))
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "wrapped Markdown paragraph"
        ) { $0.source == source }
        _ = try await MermaidDiagramIntegrationHarness.beginEditing(webView, blockIndex: 0, selectionOffset: 0)
        let wrapped = try await editorViewport(in: webView)
        #expect(wrapped.contentHeight > wrapped.lineHeight * 2)
        #expect(wrapped.scrollWidth <= wrapped.clientWidth + 1)
        #expect(wrapped.scrollHeight <= wrapped.clientHeight + 1)
        #expect(wrapped.overflowY == "visible")

        _ = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            """
            window.ImagenDocumentBridge.replaceActiveSource(
              window.ImagenDocumentBridge.inspect().editor.source + '\\nSecond line\\nThird line'
            ); 'grown'
            """
        )
        try await Task.sleep(for: .milliseconds(30))
        let grown = try await editorViewport(in: webView)
        #expect(grown.editorHeight > wrapped.editorHeight + wrapped.lineHeight)
        #expect(grown.scrollHeight <= grown.clientHeight + 1)
        #expect(grown.overflowY == "visible")
    }
}

private extension MarkdownEditingPresentationTests {
    @MainActor
    func projectionSnapshot(
        blockType: String,
        in webView: WKWebView
    ) async throws -> MarkdownProjectionSnapshot {
        let json = try await MermaidDiagramIntegrationHarness.callAsync(
            webView,
            """
            const block = [...document.querySelectorAll('.imagen-block')]
              .find(candidate => candidate.dataset.blockType === '\(blockType)');
            await window.ImagenDocumentBridge.beginEditing(Number(block.dataset.blockIndex), 0);
            const editor = document.querySelector('.imagen-block-editor');
            const line = editor.querySelector('.cm-line');
            const style = getComputedStyle(line);
            return JSON.stringify({
              visibleText: [...editor.querySelectorAll(
                '.cm-line:not(.imagen-live-separator-line):not(.imagen-live-boundary-line)'
              )]
                .map(candidate => candidate.textContent.trim()).join('\\n'),
              rawSource: editor.value,
              strongCount: editor.querySelectorAll('.imagen-live-strong').length,
              emphasisCount: editor.querySelectorAll('.imagen-live-emphasis').length,
              linkCount: editor.querySelectorAll('.imagen-live-link').length,
              codeCount: editor.querySelectorAll('.imagen-live-code').length,
              markerCount: editor.querySelectorAll('.imagen-live-list-prefix').length,
              orderedMarkerCount: editor.querySelectorAll('.imagen-live-list-prefix[data-ordered="true"]').length,
              fontSize: parseFloat(style.fontSize),
              fontWeight: parseFloat(style.fontWeight),
              lineHeight: parseFloat(style.lineHeight)
            });
            """
        )
        return try MarkdownProjectionSnapshot(json: json)
    }

    @MainActor
    func listProjectionSnapshots(in webView: WKWebView) async throws -> [MarkdownProjectionSnapshot] {
        let json = try await MermaidDiagramIntegrationHarness.callAsync(
            webView,
            """
            const snapshots = [];
            for (const block of document.querySelectorAll('.imagen-block[data-block-type="list"]')) {
              await window.ImagenDocumentBridge.beginEditing(Number(block.dataset.blockIndex), 0);
              const editor = document.querySelector('.imagen-block-editor');
              const line = editor.querySelector('.cm-line');
              const style = getComputedStyle(line);
              snapshots.push({
                visibleText: [...editor.querySelectorAll(
                  '.cm-line:not(.imagen-live-separator-line):not(.imagen-live-boundary-line)'
                )]
                  .map(candidate => candidate.textContent.trim()).join('\\n'),
                rawSource: editor.value,
                strongCount: editor.querySelectorAll('.imagen-live-strong').length,
                emphasisCount: editor.querySelectorAll('.imagen-live-emphasis').length,
                linkCount: editor.querySelectorAll('.imagen-live-link').length,
                codeCount: editor.querySelectorAll('.imagen-live-code').length,
                markerCount: editor.querySelectorAll('.imagen-live-list-prefix').length,
                orderedMarkerCount: editor.querySelectorAll('.imagen-live-list-prefix[data-ordered="true"]').length,
                fontSize: parseFloat(style.fontSize),
                fontWeight: parseFloat(style.fontWeight),
                lineHeight: parseFloat(style.lineHeight)
              });
            }
            return JSON.stringify(snapshots);
            """
        )
        let objects = try #require(
            try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]]
        )
        return try objects.map(MarkdownProjectionSnapshot.init)
    }

    @MainActor
    func editorViewport(in webView: WKWebView) async throws -> MarkdownEditorViewport {
        let json = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            """
            JSON.stringify((() => {
              const editor = document.querySelector('.imagen-block-editor');
              const scroller = editor.querySelector('.cm-scroller');
              const line = editor.querySelector('.cm-line');
              return {
                editorHeight: editor.getBoundingClientRect().height,
                contentHeight: editor.querySelector('.cm-content').getBoundingClientRect().height,
                lineHeight: parseFloat(getComputedStyle(line).lineHeight),
                scrollWidth: scroller.scrollWidth,
                clientWidth: scroller.clientWidth,
                scrollHeight: scroller.scrollHeight,
                clientHeight: scroller.clientHeight,
                overflowY: getComputedStyle(scroller).overflowY
              };
            })())
            """
        )
        return try MarkdownEditorViewport(json: json)
    }

    @MainActor
    func editGeometry(in webView: WKWebView) async throws -> MarkdownEditGeometry {
        let json = try await MermaidDiagramIntegrationHarness.callAsync(
            webView,
            """
            const block = document.querySelector('.imagen-block');
            const rendered = block.firstElementChild;
            const before = block.getBoundingClientRect();
            const beforePaddingLeft = parseFloat(getComputedStyle(rendered).paddingLeft);
            const beforeScrollY = window.scrollY;
            await window.ImagenDocumentBridge.beginEditing(0, 0);
            const editor = document.querySelector('.imagen-block-editor');
            const line = editor.querySelector('.cm-line');
            const prefix = editor.querySelector('.imagen-live-list-prefix');
            const after = block.getBoundingClientRect();
            return JSON.stringify({
              beforeScrollY,
              afterScrollY: window.scrollY,
              beforeX: before.x,
              beforeY: before.y,
              beforeWidth: before.width,
              beforeHeight: before.height,
              afterX: after.x,
              afterY: after.y,
              afterWidth: after.width,
              afterHeight: after.height,
              beforePaddingLeft,
              afterPaddingLeft: parseFloat(getComputedStyle(line).paddingLeft)
                + (prefix?.getBoundingClientRect().width || 0)
            });
            """
        )
        let object = try #require(
            try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Double]
        )
        return try MarkdownEditGeometry(object)
    }

    @MainActor
    func resize(_ window: NSWindow, to size: NSSize) {
        window.setContentSize(size)
        window.contentView?.layoutSubtreeIfNeeded()
    }
}

private struct MarkdownEditGeometry {
    let beforeScrollY: Double
    let afterScrollY: Double
    let beforeX: Double
    let beforeY: Double
    let beforeWidth: Double
    let beforeHeight: Double
    let afterX: Double
    let afterY: Double
    let afterWidth: Double
    let afterHeight: Double
    let beforePaddingLeft: Double
    let afterPaddingLeft: Double

    init(_ object: [String: Double]) throws {
        beforeScrollY = try #require(object["beforeScrollY"])
        afterScrollY = try #require(object["afterScrollY"])
        beforeX = try #require(object["beforeX"])
        beforeY = try #require(object["beforeY"])
        beforeWidth = try #require(object["beforeWidth"])
        beforeHeight = try #require(object["beforeHeight"])
        afterX = try #require(object["afterX"])
        afterY = try #require(object["afterY"])
        afterWidth = try #require(object["afterWidth"])
        afterHeight = try #require(object["afterHeight"])
        beforePaddingLeft = try #require(object["beforePaddingLeft"])
        afterPaddingLeft = try #require(object["afterPaddingLeft"])
    }
}

private struct MarkdownProjectionSnapshot {
    let visibleText: String
    let rawSource: String
    let strongCount: Int
    let emphasisCount: Int
    let linkCount: Int
    let codeCount: Int
    let markerCount: Int
    let orderedMarkerCount: Int
    let fontSize: Double
    let fontWeight: Double
    let lineHeight: Double

    init(json: String) throws {
        let object = try #require(
            try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
        )
        try self.init(object)
    }

    init(_ object: [String: Any]) throws {
        visibleText = try #require(object["visibleText"] as? String)
        rawSource = try #require(object["rawSource"] as? String)
        strongCount = try #require(object["strongCount"] as? Int)
        emphasisCount = try #require(object["emphasisCount"] as? Int)
        linkCount = try #require(object["linkCount"] as? Int)
        codeCount = try #require(object["codeCount"] as? Int)
        markerCount = try #require(object["markerCount"] as? Int)
        orderedMarkerCount = try #require(object["orderedMarkerCount"] as? Int)
        fontSize = try #require(object["fontSize"] as? Double)
        fontWeight = try #require(object["fontWeight"] as? Double)
        lineHeight = try #require(object["lineHeight"] as? Double)
    }
}

private struct MarkdownEditorViewport {
    let editorHeight: Double
    let contentHeight: Double
    let lineHeight: Double
    let scrollWidth: Double
    let clientWidth: Double
    let scrollHeight: Double
    let clientHeight: Double
    let overflowY: String

    init(json: String) throws {
        let object = try #require(
            try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
        )
        editorHeight = try #require(object["editorHeight"] as? Double)
        contentHeight = try #require(object["contentHeight"] as? Double)
        lineHeight = try #require(object["lineHeight"] as? Double)
        scrollWidth = try #require(object["scrollWidth"] as? Double)
        clientWidth = try #require(object["clientWidth"] as? Double)
        scrollHeight = try #require(object["scrollHeight"] as? Double)
        clientHeight = try #require(object["clientHeight"] as? Double)
        overflowY = try #require(object["overflowY"] as? String)
    }
}
