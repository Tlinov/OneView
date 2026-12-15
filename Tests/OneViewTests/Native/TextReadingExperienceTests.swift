import AppKit
import Foundation
@testable import OneView
@testable import OneViewApplication
import Testing
import WebKit

extension OneViewApplicationLaunchIntegrationTests {
    @MainActor
    @Test func editsAndNavigatesOneLocalTextDocument() async throws {
        let fixture = try ReadingFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let viewer = ViewerModel()
        let delegate = OneViewApplicationDelegate(viewer: viewer)
        let application = NSApplication.shared
        delegate.application(application, open: [fixture.note])
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        try await waitUntil { viewer.currentTextDocument?.url == fixture.note }
        let presentation = try #require(viewer.currentTextPresentation)
        let web = presentation.inputState
        let window = try #require(web.window)
        defer {
            window.orderOut(nil)
            window.close()
            withExtendedLifetime(delegate) {}
        }
        try await checkPreview(in: web)
        try await NativeTestApplication.withInputFocus(in: window) {
            _ = window.makeFirstResponder(web)
            try await editCell(in: web, window: window, viewer: viewer, fixture: fixture)
            let link = "[data-oneview-reference-kind=wiki]"
            try await selectLinkText(in: web)
            let departure = await presentation.readingPosition()
            #expect(viewer.currentTextDocument?.url == fixture.note)
            try await click(at: glyph(in: link, index: 1, web: web), in: window)
            try await waitUntil { viewer.committedAssetURL == fixture.other }
            let target = try #require(viewer.currentTextPresentation)
            try await checkHeadingPlacement(in: target.inputState)
            let original = try #require(departure)
            #expect(original.position > 0)
            let held = try #require(viewer.readingHistory.back.last?.position)
            #expect(held.position == original.position)
            viewer.moveInReadingHistory(backwards: true)
            try await waitUntil { viewer.committedAssetURL == fixture.note }
            let restored = try #require(viewer.currentTextPresentation)
            try await expectReadingPosition(original, in: restored)
            #expect(!viewer.readingHistory.forward.isEmpty)
        }
        #expect(try String(contentsOf: fixture.note, encoding: .utf8) == fixture.source)
        viewer.open(fixture.plain)
        try await waitUntil { viewer.currentTextDocument?.url == fixture.plain }
        let plain = try #require(viewer.currentTextPresentation)
        try await NativeTestApplication.withInputFocus(in: window) {
            try await editPlainHeading(in: plain, window: window, fixture: fixture)
        }
    }

    @MainActor
    @Test func mousePressPlacesTheVisibleCaretAtTheClickedCharacter() async throws {
        let source = "ЗАМЕТКА\n\nПервая строка.\n\nВторая **строка** для ввода.\n\nПоследняя строка."
        let document = EditableTextDocument(
            url: URL(fileURLWithPath: "/tmp/caret-\(UUID().uuidString).txt"), format: .source(.plain), source: source
        )
        let (window, web) = try await MermaidDiagramIntegrationHarness.hostedWindow(for: document)
        defer { window.orderOut(nil) }
        window.setContentSize(CGSize(width: 820, height: 640))
        window.contentView?.layoutSubtreeIfNeeded()
        try await NativeTestApplication.withInputFocus(in: window) {
            let last = ".cm-content > .cm-line:last-child"
            try await checkCaretPress(last, index: 2, text: "Последняя строка.", source: source, web: web)
            try await checkCaretPress(".oneview-strong", index: 2, text: "строка**", source: source, web: web)
            try await expectSourceBlock("Вторая **строка** для ввода.", in: web)
            let selected = try await js("""
            OneViewDocumentBridge.find("Первая");
            document.querySelector('.cm-content').blur();
            return OneViewDocumentBridge.inspect().editor.selectedText;
            """, web)
            #expect(selected == "Первая")
            try await checkCaretPress(last, index: 5, text: "Последняя строка.", source: source, web: web)
        }
        #expect(document.source == source)
        #expect(!document.isModified)
    }

    @MainActor
    private func checkCaretPress(
        _ selector: String, index: Int, text: String, source: String, web: WKWebView
    ) async throws {
        let point = try await glyph(in: selector, index: index, web: web)
        let window = try #require(web.window)
        let expected = (source as NSString).range(of: text).location + index
        _ = try await js("""
        window.caretPress = null;
        document.querySelector('.cm-content').addEventListener('pointerdown', event => {
          const head = OneViewDocumentBridge.inspect().editor.selection.head;
          requestAnimationFrame(() => {
            const marker = document.querySelector('.cm-cursor-primary');
            const rect = marker?.getBoundingClientRect();
            const near = rect?.height > 0 && Number(getComputedStyle(marker.parentElement).opacity) > 0 &&
              getComputedStyle(marker).visibility === 'visible' && Math.abs(event.clientX - rect.left) < 9 &&
              event.clientY >= rect.top - 2 && event.clientY <= rect.bottom + 2;
            const details = {pointer:[event.clientX,event.clientY], caret:rect?.toJSON(),
              focused:document.activeElement.className};
            window.caretPress = [head, near ? 'visible' : JSON.stringify(details)].join(',');
          });
        }, {once:true});
        return 'ok';
        """, web)
        try await waitUntil { NSApp.isActive && window.isKeyWindow }
        let events = try [NSEvent.EventType.leftMouseDown, .leftMouseUp].map { kind in
            try #require(NSEvent.mouseEvent(
                with: kind, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
                pressure: kind == .leftMouseDown ? 1 : 0
            ))
        }
        NSApp.postEvent(events[0], atStart: false)
        defer { NSApp.postEvent(events[1], atStart: false) }
        let result = try await js("""
        for(let i=0;i<40 && !window.caretPress;i++) await new Promise(requestAnimationFrame);
        return String(window.caretPress);
        """, web)
        #expect(result == "\(expected),visible")
    }

    @MainActor
    private func editPlainHeading(
        in presentation: TextPresentationController, window: NSWindow, fixture: ReadingFixture
    ) async throws {
        let web = presentation.inputState
        let title = "НАМЕРЕНИЕ АМИРА"
        #expect(try await js("return document.querySelector('.oneview-heading-1').textContent", web) == title)
        #expect(try await js("return document.querySelector('.oneview-heading-3').textContent", web) == "Назначение")
        try await click(at: glyph(in: ".oneview-heading-1", index: 3, web: web), in: window)
        try await expectSourceBlock("# " + title, in: web)
        let before = try await js("""
        const bridge = OneViewDocumentBridge;
        return bridge.snapshot(bridge.activeDocumentID(), false).source;
        """, web)
        #expect(before == fixture.raw)
        _ = try await js("""
        document.querySelector('.cm-content').dispatchEvent(new KeyboardEvent('keydown', {key:'Escape',bubbles:true}));
        return 'ok';
        """, web)
        try await expectSourceBlock("", in: web)
        await presentation.setViewMode(.source)
        #expect(try await js("return document.querySelector('.cm-line').textContent", web) == title)
        await presentation.setViewMode(.automatic)
        try await click(at: glyph(in: ".oneview-heading-1", index: 3, web: web), in: window)
        try await expectSourceBlock("# " + title, in: web)
        try await click(at: glyph(in: ".oneview-source-block", index: 0, web: web), in: window)
        let input = try #require(window.firstResponder as? NSTextInputClient)
        input.insertText("#", replacementRange: .init(location: NSNotFound, length: 0))
        try await expectSourceBlock("## " + title, in: web)
        let changed = "## " + fixture.raw
        try await waitUntil { (try? Data(contentsOf: fixture.plain)) == Data(changed.utf8) }
        _ = try await js("document.querySelector('.cm-content').blur(); return 'ok'", web)
        #expect(try await js("return document.querySelector('.oneview-heading-2').textContent", web) == title)
        _ = try await js("OneViewDocumentBridge.undo(); return 'ok'", web)
        try await waitUntil { (try? Data(contentsOf: fixture.plain)) == Data(fixture.raw.utf8) }
        #expect(try await js("return OneViewDocumentBridge.inspect().source", web) == fixture.raw)
    }

    @MainActor
    private func checkHeadingPlacement(in web: WKWebView) async throws {
        let landed = try await js("""
        for(let i=0; i<60; i++) {
          const heading=[...document.querySelectorAll('.oneview-heading-2')].find(e=>e.textContent.includes('Итоги'));
          const y=heading?.getBoundingClientRect().top;
          if(y>=0 && y<80) return 'aligned';
          await new Promise(requestAnimationFrame);
        }
        const heading=[...document.querySelectorAll('.oneview-heading-2')].find(e=>e.textContent.includes('Итоги'));
        return JSON.stringify({ top:heading?.getBoundingClientRect().top, place:OneViewDocumentBridge.readingPosition(),
            first:document.querySelector('.cm-line')?.textContent,
            document:OneViewDocumentBridge.inspect().source.slice(0,24) });
        """, web)
        #expect(landed == "aligned")
    }

    @MainActor
    private func expectReadingPosition(
        _ expected: TextReadingPosition, in presentation: TextPresentationController
    ) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        var location = await presentation.readingPosition()
        while location?.position != expected.position || abs((location?.top ?? .infinity) - expected.top) > 2 {
            guard ContinuousClock.now < deadline else { break }
            try await Task.sleep(for: .milliseconds(20))
            location = await presentation.readingPosition()
        }
        let actual = try #require(location)
        #expect(actual.position == expected.position)
        #expect(abs(actual.top - expected.top) <= 2)
        #expect(abs(actual.left - expected.left) <= 1)
    }

    @MainActor
    private func checkPreview(in web: WKWebView) async throws {
        #expect(try await js("return String(document.querySelectorAll('.oneview-task-checkbox').length)", web) == "1")
        let markers = try await js("""
        return [...document.querySelectorAll('.oneview-list-marker')].map(node => node.textContent).join(',');
        """, web)
        #expect(markers == "1.,2.,-")
        #expect(try await js("return document.querySelector('.oneview-table-row .oneview-strong').textContent", web)
            == "готово")
        let displayed = try await js("""
        OneViewDocumentBridge.selectAll();
        return OneViewDocumentBridge.displayedSelection();
        """, web)
        #expect(displayed.contains("Просто жирный и курсив."))
        #expect(displayed.contains("Встреча"))
        #expect(!displayed.contains("[[Meeting"))
        #expect(displayed.contains("example.org › article"))
    }

    @MainActor
    private func editCell(
        in web: TextDocumentWebView, window: NSWindow, viewer: ViewerModel, fixture: ReadingFixture
    ) async throws {
        let paragraphPoint = try await glyph(in: ".cm-line:has(.oneview-emphasis)", index: 2, web: web)
        try await click(at: paragraphPoint, in: window)
        try await expectSourceBlock("Просто **жирный** и *курсив*.", in: web)
        let point = try await glyph(in: ".oneview-table-row [role=cell]", index: 2, web: web)
        try await click(at: point, in: window)
        try await waitUntil { web.isEditingDocument }
        try await expectSourceBlock("| Имя | Статус |\n| --- | --- |\n| A | **готово** |\n| B | точно |", in: web)
        #expect(try await js("return document.querySelector('.oneview-emphasis').textContent", web) == "курсив")
        let selection = try await js("return String(OneViewDocumentBridge.inspect().editor.selection.head)", web)
        let offset = (fixture.source as NSString).range(of: "точно").location
        #expect(Int(selection) == offset + 1)
        let afterTab = try await js("""
        const content=document.querySelector('.cm-content');
        const tab=shift=>content.dispatchEvent(new KeyboardEvent('keydown', {
          key:'Tab', code:'Tab', shiftKey:shift, bubbles:true, cancelable:true
        }));
        tab(true);
        const previous=OneViewDocumentBridge.inspect().editor.selection.head;
        tab(false);
        return [previous,OneViewDocumentBridge.inspect().editor.selection.head].join(',');
        """, web)
        let previous = (fixture.source as NSString).range(of: "| B |").location + 2
        #expect(afterTab == "\(previous),\(offset)")
        let input = try #require(window.firstResponder as? NSTextInputClient)
        input.insertText("!", replacementRange: .init(location: NSNotFound, length: 0))
        try await waitUntil { (try? String(contentsOf: fixture.note, encoding: .utf8))?.contains("!") == true }
        let saved = try String(contentsOf: fixture.note, encoding: .utf8)
        #expect(saved.replacingOccurrences(of: "!", with: "") == fixture.source)
        _ = try await js("OneViewDocumentBridge.undo(); return 'ok'", web)
        try await waitUntil { viewer.currentTextDocument?.source == fixture.source }
        _ = try await js("document.querySelector('.cm-content').blur(); return 'ok'", web)
    }

    @MainActor
    private func expectSourceBlock(_ expected: String, in web: WKWebView) async throws {
        let value = try await MermaidDiagramIntegrationHarness.callAsync(web, """
        const read = () => [...document.querySelectorAll('.oneview-source-block')]
          .filter(line => line.getBoundingClientRect().height > 0).map(line => line.innerText).join('\\n');
        for (let i = 0; i < 60 && read() !== expected; ++i) await new Promise(requestAnimationFrame);
        return read();
        """, arguments: ["expected": expected])
        #expect(value == expected)
    }

    @MainActor
    private func js(_ script: String, _ web: WKWebView) async throws -> String {
        try await MermaidDiagramIntegrationHarness.callAsync(web, script)
    }

    @MainActor
    private func selectLinkText(in web: WKWebView) async throws {
        _ = try await js("""
        const scroller=document.querySelector('.cm-scroller');
        let stable=0;
        for (let i=0; i<90 && stable<4; i++) {
          scroller.scrollTop=scroller.scrollHeight;
          await new Promise(requestAnimationFrame);
          const rect=document.querySelector('[data-oneview-reference-kind=wiki]')?.getBoundingClientRect();
          stable=rect && rect.top>=0 && rect.bottom<innerHeight ? stable+1 : 0;
        }
        if(stable<4) throw Error('Wiki link did not become visible at the end of the note');
        return 'ok';
        """, web)
        // AppKit's postEvent does not set the system-wide depressed button mask.
        // Give WebKit the same pointer and mouse events a held button produces.
        let result = try await js("""
        const link = document.querySelector('[data-oneview-reference-kind=wiki]');
        link.scrollIntoView({block:'nearest'});
        const range = document.createRange(), node=link.firstChild;
        const atPoint = at => {
          range.setStart(node,at); range.setEnd(node,at+1);
          const rect=range.getBoundingClientRect();
          return {clientX:rect.x+rect.width/2,clientY:rect.y+rect.height/2};
        };
        const start=atPoint(1), end=atPoint(5);
        const send=(type, point, buttons) => {
          const target=document.elementFromPoint(point.clientX,point.clientY);
          const EventType=type.startsWith('pointer') ? PointerEvent : MouseEvent;
          const event=new EventType(type,{bubbles:true,cancelable:true,buttons,button:0,detail:1,
            pointerId:1,pointerType:'mouse',...point});
          target.dispatchEvent(event);
        };
        send('pointerdown',start,1); send('mousedown',start,1);
        send('pointermove',end,1); send('mousemove',end,1);
        send('pointerup',end,0); send('mouseup',end,0); send('click',end,0);
        return OneViewDocumentBridge.inspect().editor.selectedText;
        """, web)
        #expect(!result.isEmpty)
        #expect("Встреча".contains(result))
    }

    @MainActor
    private func glyph(in selector: String, index: Int, web: WKWebView) async throws -> CGPoint {
        let coords = try await MermaidDiagramIntegrationHarness.callAsync(web, """
        const target = () => [...document.querySelectorAll(selector)].at(-1);
        target().scrollIntoView({block:'nearest'});
        let last;
        for (let i = 0; i < 30; i++) {
          await new Promise(requestAnimationFrame);
          const element = target();
          const node = document.createTreeWalker(element, NodeFilter.SHOW_TEXT).nextNode();
          const range = document.createRange(); range.setStart(node,index); range.setEnd(node,index+1);
          const rect = range.getBoundingClientRect(), x = rect.x + rect.width / 4, y = rect.y + rect.height / 2;
          const point = [x,y,innerWidth].join(',');
          if (last === point && element.contains(document.elementFromPoint(x,y))) return point;
          last = point;
        }
        throw Error('Glyph '+selector+' did not stabilize at a visible position: '+last);

        """, arguments: ["selector": selector, "index": index]).split(separator: ",").compactMap { Double($0) }
        try #require(coords.count == 3)
        let scale = web.bounds.width / coords[2]
        let vertical = coords[1] * scale
        return web.convert(CGPoint(x: coords[0] * scale, y: web.isFlipped ? vertical : web.bounds.height - vertical),
                           to: nil)
    }

    @MainActor
    func click(at point: CGPoint, in window: NSWindow) async throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1
            ))
            NSApp.postEvent(event, atStart: false)
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}

private struct ReadingFixture {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var note: URL {
        root.appendingPathComponent("Plan.md")
    }

    var other: URL {
        root.appendingPathComponent("Meeting.md")
    }

    var plain: URL {
        root.appendingPathComponent("Note.txt")
    }

    let raw = "НАМЕРЕНИЕ АМИРА\r\nПодзаголовок\nСтрока без пустого разделителя.\r\n\r\nНазначение\r\n\r\nСтрока 🙂.\r\n"
    let source = """
    # План

    Просто **жирный** и *курсив*.
    1. первый
    2. второй

    Пример `[x]` и [x] в абзаце.
    - [ ] задача

    | Имя | Статус |
    | --- | --- |
    | A | **готово** |
    | B | точно |

    \(String(repeating: "Заметка для чтения.\n\n", count: 30))
    [[Meeting#Итоги|Встреча]]

    https://example.org/folder/article
    """

    init() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try source.write(to: note, atomically: true, encoding: .utf8)
        let paragraphs = String(repeating: "Длинный абзац\n\n", count: 70)
        let meeting = "# Встреча\n\n" + paragraphs + "## Итоги\n\n" + paragraphs
        try meeting.write(to: other, atomically: true, encoding: .utf8)
        try raw.write(to: plain, atomically: true, encoding: .utf8)
    }
}
