import AppKit
import Foundation
@testable import OneView
@testable import OneViewApplication
import Testing
import WebKit

extension OneViewApplicationLaunchIntegrationTests {
    @MainActor
    @Test func textViewChoiceSurvivesNavigationAndANewSession() async throws {
        NativeTestApplication.prepareForVisibleEvidence()
        let suite = "oneview-text-mode-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let plain = root.appendingPathComponent("note.txt"), markdown = root.appendingPathComponent("note.md")
        let raw = "ЗАМЕТКА\r\n\r\nТочный **текст**.\n\tПоследняя строка."
        let marked = "# Заголовок\n\n- [ ] **Слово** и [[ссылка|подпись]]"
        try Data(raw.utf8).write(to: plain)
        try Data(marked.utf8).write(to: markdown)

        let viewer = ViewerModel(preferences: OneViewPreferences(defaults: defaults))
        let delegate = OneViewApplicationDelegate(viewer: viewer)
        delegate.application(NSApplication.shared, open: [plain])
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        try await waitUntil { viewer.currentTextDocument?.url == plain && viewer.pendingAsset == nil }
        let text = try #require(viewer.currentTextPresentation)
        try await waitUntil { text.inputState.window?.isVisible == true }
        let window = try #require(text.inputState.window)
        defer { window.orderOut(nil); window.close(); withExtendedLifetime(delegate) {} }
        #expect(text.viewMode == .automatic)
        try await pressModeButton(window, viewer, action: "text.view_source", current: "text.view.reading")
        try await waitUntil { text.viewMode == .source }
        let screen = try #require(window.screen)
        let available = window.contentRect(forFrameRect: screen.visibleFrame).size
        let defaultWidth = min(944, available.width)
        try await waitUntil { abs(window.contentView!.bounds.width - defaultWidth) <= 1 }
        let customSize = CGSize(width: min(806, available.width), height: min(630, available.height))
        window.setContentSize(customSize)
        NotificationCenter.default.post(name: NSWindow.didEndLiveResizeNotification, object: window)
        #expect(viewer.preferences.sourceWindowSize == customSize)
        let menus = OneViewMenuController(viewer: viewer, controls: ViewerControls())
        let viewMenu = try #require(menus.makeMainMenu().item(withTitle: OneViewL10n.string("menu.view"))?.submenu)
        let item = try #require(viewMenu.item(withTitle: OneViewL10n.string("text.view_source")))
        #expect(menus.validateMenuItem(item) && item.state == .on)
        try await expectLiteralDocument(raw, in: text.inputState)
        let found = try await MermaidDiagramIntegrationHarness.callAsync(text.inputState, """
        const b = OneViewDocumentBridge;
        const inferred = b.find('#');
        b.revealSource(3);
        const forward = b.find('ЗАМЕТКА');
        b.revealSource(3);
        return JSON.stringify([inferred, forward, b.find('ЗАМЕТКА', true)]);
        """)
        #expect(found == "[false,true,true]")
        viewer.open(markdown)
        try await waitUntil { viewer.currentTextDocument?.url == markdown }
        let next = try #require(viewer.currentTextPresentation)
        #expect(next.viewMode == .source)
        try await expectLiteralDocument(marked, in: next.inputState)
        try await pressModeButton(window, viewer, action: "text.view.show_reading", current: "text.view.source")
        try await waitUntil { next.viewMode == .automatic }
        viewMenu.performActionForItem(at: viewMenu.index(of: item))
        try await waitUntil { next.viewMode == .source }
        try await waitUntil { window.contentView?.bounds.size == customSize }
        try await checkColdSourceEditing(plain, source: raw, suite: suite, windowSize: customSize)
        #expect(try Data(contentsOf: markdown) == Data(marked.utf8))
    }

    @MainActor
    @Test(arguments: [3, 160])
    func sourceGutterReachesTheWindowEdge(lineCount: Int) async throws {
        NativeTestApplication.prepareForVisibleEvidence()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("gutter-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: url) }
        try (1 ... lineCount).map { "Line \($0)" }.joined(separator: "\n")
            .write(to: url, atomically: true, encoding: .utf8)
        let viewer = ViewerModel()
        viewer.preferences.textViewMode = .source
        let delegate = OneViewApplicationDelegate(viewer: viewer)
        delegate.application(NSApplication.shared, open: [url])
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        try await waitUntil { viewer.currentTextDocument?.url == url && viewer.pendingAsset == nil }
        let web = try #require(viewer.currentTextPresentation?.inputState)
        let window = try #require(web.window)
        defer { window.orderOut(nil); window.close(); withExtendedLifetime(delegate) {} }
        try await NativeTestApplication.withInputFocus(in: window) {
            try await expectGutterAtWindowEdge(web, in: window, scrollToEnd: false)
            let resized = CGSize(width: 480, height: 400)
            window.setContentSize(resized)
            try await expectGutterAtWindowEdge(web, in: window, scrollToEnd: true)
            #expect(window.contentView?.bounds.size == resized)
        }
    }

    @MainActor
    private func expectGutterAtWindowEdge(
        _ web: TextDocumentWebView, in window: NSWindow, scrollToEnd: Bool
    ) async throws {
        let content = try #require(window.contentView)
        content.layoutSubtreeIfNeeded()
        _ = try await waitForAppliedViewport(in: web)
        let coversEdge = try await MermaidDiagramIntegrationHarness.callAsync(web, """
        const scroller = document.querySelector('.cm-scroller');
        scroller.scrollTop = scrollToEnd ? scroller.scrollHeight : 0;
        await new Promise(requestAnimationFrame);
        await new Promise(requestAnimationFrame);
        const gutter = scroller.querySelector('.cm-gutters');
        const box = gutter.getBoundingClientRect();
        const gutterHit = document.elementFromPoint(box.left + box.width / 2, height - 1);
        const textHit = document.elementFromPoint(scroller.clientWidth / 2, height - 1);
        return String(gutter.contains(gutterHit) && scroller.contains(textHit));
        """, arguments: ["height": content.bounds.height, "scrollToEnd": scrollToEnd])
        #expect(coversEdge == "true")
    }

    @MainActor
    private func pressModeButton(
        _ window: NSWindow,
        _ viewer: ViewerModel,
        action: String,
        current: String
    ) async throws {
        viewer.setHoveredChromeZones([.top])
        defer { viewer.setHoveredChromeZones([]) }
        func modeButtons(in view: NSView) -> [NSButton] {
            if let button = view as? NSButton, button.accessibilityIdentifier() == "viewer.text.viewMode" {
                return [button]
            }
            return view.subviews.flatMap { modeButtons(in: $0) }
        }
        let content = try #require(window.contentView)
        try await waitUntil {
            content.layoutSubtreeIfNeeded()
            return modeButtons(in: content).contains { $0.isEnabled && $0.toolTip == OneViewL10n.string(action) }
        }
        let buttons = modeButtons(in: content)
        #expect(buttons.count == 1)
        let button = try #require(buttons.first)
        #expect(button.bounds.width == 28 && button.bounds.height == 28)
        #expect(button.accessibilityLabel() == OneViewL10n.string(action))
        #expect(button.accessibilityValue() as? String == OneViewL10n.string(current))
        try await NativeTestApplication.withInputFocus(in: window) {
            let center = CGPoint(x: button.bounds.midX, y: button.bounds.midY)
            try await click(at: button.convert(center, to: nil), in: window)
        }
    }

    @MainActor
    private func checkColdSourceEditing(_ url: URL, source: String, suite: String, windowSize: CGSize) async throws {
        let preferences = OneViewPreferences(defaults: UserDefaults(suiteName: suite))
        let viewer = ViewerModel(preferences: preferences)
        let delegate = OneViewApplicationDelegate(viewer: viewer)
        delegate.application(NSApplication.shared, open: [url])
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        try await waitUntil { viewer.currentTextDocument?.url == url }
        let text = try #require(viewer.currentTextPresentation)
        let window = try #require(text.inputState.window)
        defer { window.orderOut(nil); window.close(); withExtendedLifetime(delegate) {} }
        try await waitUntil { window.isVisible && window.contentView?.bounds.size == windowSize }
        #expect(text.viewMode == .source)
        try await expectLiteralDocument(source, in: text.inputState)
        let edited = try await MermaidDiagramIntegrationHarness.callAsync(text.inputState, """
        const b = OneViewDocumentBridge;
        document.querySelector('.cm-content').focus();
        if (!b.find('Точный')) return 'missing';
        document.execCommand('insertText', false, 'Новый');
        await new Promise(resolve => setTimeout(resolve, 0));
        return b.inspect().source;
        """)
        #expect(edited == source.replacingOccurrences(of: "Точный", with: "Новый"))
        viewer.toggleTextViewMode()
        try await waitUntil { text.viewMode == .automatic }
        let restored = try await MermaidDiagramIntegrationHarness.callAsync(text.inputState, """
        const b = OneViewDocumentBridge;
        const heading = document.querySelector('.oneview-heading-1')?.textContent;
        return heading === 'ЗАМЕТКА' && b.undo() ? b.inspect().source : 'missing heading or undo';
        """)
        #expect(restored == source)
        try await waitUntil { viewer.currentTextDocument?.source == source }
        let saved = await viewer.currentTextDocument?.flush()
        #expect(saved == true)
        #expect(try Data(contentsOf: url) == Data(source.utf8))
        #expect(OneViewPreferences(defaults: UserDefaults(suiteName: suite)).textViewMode == .automatic)
    }

    @MainActor
    private func expectLiteralDocument(_ source: String, in web: WKWebView) async throws {
        let visible = try await MermaidDiagramIntegrationHarness.callAsync(web, """
        const el = document.querySelector('.cm-editor[data-oneview-view=source]');
        const preview = el?.querySelector('.oneview-heading,.oneview-task-checkbox,.oneview-diagram');
        if (!el?.querySelector('.cm-lineNumbers') || preview) {
          return 'missing literal view';
        }
        return Array.from(el.querySelectorAll('.cm-content > .cm-line'), line => line.textContent).join('\\n');
        """)
        #expect(visible == source.replacingOccurrences(of: "\r\n", with: "\n"))
    }
}
