import AppKit
@testable import OneView
import Testing
import WebKit

extension TextDocumentEditorIntegrationTests {
    @Test func literalTXTColorsItsOutlineAndKeepsTheActualFileText() async throws {
        let source = "НАМЕРЕНИЕ АМИРА\r\nПодзаголовок\nОбычный абзац.\r\n\r\nНазначение\n\n1. ОБЩАЯ ЦЕЛЬ\n\n" +
            "Строка с **акцентом** и [[Заметка]].\n\n~~~\n\n2. ВНУТРИ ПРИМЕРА\n\n~~~"
        let doc = EditableTextDocument(url: temporaryURL(extension: "txt"), format: .source(.plain), source: source)
        let (window, web) = try await MermaidDiagramIntegrationHarness.hostedWindow(for: doc, viewMode: .source)
        defer { window.orderOut(nil) }
        let probes = [
            "НАМЕРЕНИЕ": "#8dd2ff", "Подзаголовок": "body", "Обычный": "body", "Назначение": "#8dd2ff",
            "ОБЩАЯ ЦЕЛЬ": "#8dd2ff", "акцентом": "#f1d395", "Заметка": "#8cdbdb", "ВНУТРИ ПРИМЕРА": "body",
        ]
        try await expectTokenColors(probes, in: web)
        let displayed = try await MermaidDiagramIntegrationHarness.callAsync(web, #"""
        return [...document.querySelectorAll('.cm-content > .cm-line')].map(line => line.textContent).join('\n');
        """#)
        #expect(displayed == source.replacingOccurrences(of: "\r\n", with: "\n"))
        #expect(doc.source == source && !doc.isModified)

        _ = try await MermaidDiagramIntegrationHarness.callAsync(web, """
        const b = OneViewDocumentBridge;
        await b.setDocumentView('automatic', b.activeDocumentID());
        await b.setDocumentView('source', b.activeDocumentID());
        """)
        try await expectTokenColors(probes, in: web)
        let edited = try await MermaidDiagramIntegrationHarness.callAsync(web, """
        const b = OneViewDocumentBridge;
        document.querySelector('.cm-content').focus();
        b.find('Назначение');
        document.execCommand('insertText', false, 'обычная строка.');
        await new Promise(resolve => setTimeout(resolve, 0));
        return b.inspect().source;
        """)
        #expect(edited == source.replacingOccurrences(of: "Назначение", with: "обычная строка."))
        try await expectTokenColors(["обычная строка.": "body"], in: web)
        let undone = try await MermaidDiagramIntegrationHarness.callAsync(web, """
        const b = OneViewDocumentBridge; b.undo(); return b.inspect().source;
        """)
        #expect(undone == source)
        try await expectTokenColors(["Назначение": "#8dd2ff"], in: web)
    }

    @Test func namedFencesAndExposedMarkdownBlocksUseTheirOwnSyntax() async throws {
        let source = """
        ## План
        Ссылка [сайт](https://example.org) и один `аргумент`.

        ~~~JS
        function greet() { return "hello" + 42 }
        ~~~
        ~~~not-javascript
        return untouched
        ~~~
        """
        let doc = EditableTextDocument(url: temporaryURL(extension: "md"), format: .markdown, source: source)
        let (window, web) = try await MermaidDiagramIntegrationHarness.hostedWindow(for: doc, viewMode: .source)
        defer { window.orderOut(nil) }
        let code = ["function": "#ff9ed0", "greet": "#f1d395", "hello": "#a6dba0", "42": "#efbc86"]
        try await expectTokenColors(code, in: web)
        try await expectTokenColors([
            "##": "#c0b8ca", "План": "#8dd2ff", "https://": "#8cdbdb", "аргумент": "#e9c09b",
            "return untouched": "body",
        ], in: web)
        #expect(doc.source == source && !doc.isModified)
        _ = try await MermaidDiagramIntegrationHarness.callAsync(web, """
        const b = OneViewDocumentBridge;
        document.querySelector('.cm-content').focus();
        b.find('not-javascript');
        document.execCommand('insertText', false, 'js');
        """)
        try await expectTokenColors(["return untouched": "#ff9ed0"], in: web)
        let languages = try await MermaidDiagramIntegrationHarness.callAsync(web, """
        const b = OneViewDocumentBridge;
        b.undo();
        await b.setDocumentView('automatic', b.activeDocumentID());
        b.revealSource(4);
        return JSON.stringify(b.inspect().language.loads);
        """)
        #expect(languages == #"{"javascript":1}"#)
        try await expectTokenColors(["##": "#c0b8ca", "План": "#8dd2ff"], in: web)
        try await expectTokenColors(code, in: web)
        #expect(doc.source == source)
    }

    @Test func structuredFilesShareTokenColorsWithCode() async throws {
        func check(_ ext: String, _ source: String, _ colors: [String: String]) async throws {
            let url = temporaryURL(extension: ext)
            let format = try #require(TextDocumentFormat.detect(url))
            let doc = EditableTextDocument(url: url, format: format, source: source)
            let (window, web) = try await MermaidDiagramIntegrationHarness.hostedWindow(for: doc, viewMode: .source)
            defer { window.orderOut(nil) }
            try await expectTokenColors(colors, in: web)
            #expect(doc.source == source && !doc.isModified)
        }
        try await check("js", "function greet() { return 42 }", ["function": "#ff9ed0", "greet": "#f1d395"])
        try await check("log", "2026-11-18T12:30:00Z [ERROR] cache=stale", ["ERROR": "#ffa69d", "cache": "#c8bff7"])
        let csv = "name,value\n\"first, line\nand \"\"quote\"\"\",42"
        try await check("csv", csv, ["quote": "#a6dba0", "42": "#efbc86"])
        try await check("tsv", "name\tvalue\nplain\t15", ["plain": "body", "15": "#efbc86"])
        try await check("mmd", "flowchart LR\n A --> B\n %% note", ["flowchart": "#ff9ed0", "-->": "#a7d8de"])
        try await check(
            "tex",
            "\\section{Intro}\n% note\n$L = R$",
            ["\\section": "#8dd2ff", "% note": "#b0bdca"]
        )
        try await check(
            "bib",
            "@article{tlinov2026,\n  title = {Distinguishability}\n}",
            ["@article": "#ff9ed0", "tlinov2026": "#c8bff7"]
        )
    }

    @Test func markdownAndLatexReadingModesRenderNativeMathMLAndDiscloseSourceOnClick() async throws {
        let mdSource = """
        ## Различимость
        Координаты $x_1, y_2$ и пара $\\frac{+1}{-1}$.

        $$
        \\begin{array}{|c|c|}
        \\hline
        +1 & -1 \\\\
        \\hline
        \\end{array}
        $$
        """
        let mdDoc = EditableTextDocument(
            url: temporaryURL(extension: "md"),
            format: .markdown,
            source: mdSource
        )
        let (mdWindow, mdWeb) = try await MermaidDiagramIntegrationHarness.hostedWindow(
            for: mdDoc,
            viewMode: .automatic
        )
        defer { mdWindow.orderOut(nil) }

        let mdMathSummary = try await MermaidDiagramIntegrationHarness.callAsync(mdWeb, """
        const inlineCount = document.querySelectorAll('.oneview-math-inline math').length;
        const blockCount = document.querySelectorAll('.oneview-math-block math').length;
        const hasFraction = document.querySelectorAll('mfrac').length >= 1;
        const hasTable = document.querySelectorAll('mtable').length >= 1;
        return JSON.stringify({ inlineCount, blockCount, hasFraction, hasTable });
        """)
        #expect(mdMathSummary == #"{"inlineCount":2,"blockCount":1,"hasFraction":true,"hasTable":true}"#)
        #expect(mdDoc.source == mdSource && !mdDoc.isModified)

        let texSource = """
        \\section{Различимость}
        Свободный ход $L = R$ и окно $W_R$.
        \\begin{equation}
        \\dfrac{+1}{-1}
        \\end{equation}
        """
        let texDoc = EditableTextDocument(
            url: temporaryURL(extension: "tex"),
            format: .source(.latex),
            source: texSource
        )
        let (texWindow, texWeb) = try await MermaidDiagramIntegrationHarness.hostedWindow(
            for: texDoc,
            viewMode: .automatic
        )
        defer { texWindow.orderOut(nil) }

        let texReadingSummary = try await MermaidDiagramIntegrationHarness.callAsync(texWeb, """
        const heading = document.querySelector('.oneview-heading-2')?.textContent?.trim() ?? '';
        const mathNodes = document.querySelectorAll('math').length;
        const b = OneViewDocumentBridge;
        await b.setDocumentView('source', b.activeDocumentID());
        const sourceGutters = document.querySelectorAll('.cm-lineNumbers').length;
        return JSON.stringify({ heading, mathNodes, sourceGutters });
        """)
        #expect(texReadingSummary == #"{"heading":"Различимость","mathNodes":3,"sourceGutters":1}"#)
        #expect(texDoc.source == texSource && !texDoc.isModified)
    }

    @Test func clickingShiftedLatexFormulaRevealsItsCurrentSource() async throws {
        let doc = EditableTextDocument(
            url: temporaryURL(extension: "tex"),
            format: .source(.latex),
            source: "text\n\n$$x+y$$\n"
        )
        let (window, web) = try await MermaidDiagramIntegrationHarness.hostedWindow(for: doc, viewMode: .automatic)
        defer { window.orderOut(nil) }
        let result = try await MermaidDiagramIntegrationHarness.callAsync(web, """
        const bridge = OneViewDocumentBridge;
        bridge.revealSource(1);
        const before = document.querySelector('.oneview-math-block math');
        document.execCommand('insertText', false, 'abc');
        // Let CodeMirror consume the DOM mutation even when the window is occluded.
        await new Promise(resolve => setTimeout(resolve, 0));
        const host = document.querySelector('.oneview-math-block');
        const retained = before !== null && host.querySelector('math') === before;
        host.click();
        return JSON.stringify([retained, bridge.inspect().editor.selection.head]);
        """)
        #expect(result == "[true,9]")
    }

    private func expectTokenColors(_ probes: [String: String], in web: WKWebView) async throws {
        let mismatch = try await MermaidDiagramIntegrationHarness.callAsync(web, """
        const content = document.querySelector('.cm-content'), sample = document.createElement('span');
        const targetColor = color => {
          if (color === 'body') return getComputedStyle(content).color;
          sample.style.color = color;
          return sample.style.color;
        };
        const ink = token => {
          for (const line of content.querySelectorAll('.cm-line')) {
            let at = line.textContent.indexOf(token);
            if (at < 0) continue;
            const walker = document.createTreeWalker(line, NodeFilter.SHOW_TEXT);
            for (let node; (node = walker.nextNode()); at -= node.length) {
              if (at < node.length) return getComputedStyle(node.parentElement).color;
            }
          }
          return 'missing';
        };
        const deadline = performance.now() + 4000;
        let mismatch;
        do {
          mismatch = Object.entries(probes).filter(([token, color]) => ink(token) !== targetColor(color));
          if (!mismatch.length) return '';
          await new Promise(resolve => setTimeout(resolve, 25));
        } while (performance.now() < deadline);
        return mismatch.map(([token, color]) => token + ' rendered ' + ink(token) + ', expected ' + color).join('\\n');
        """, arguments: ["probes": probes])
        #expect(mismatch.isEmpty, "\(mismatch)")
    }
}
