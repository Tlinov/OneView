import AppKit
import Foundation
@testable import OneView
@testable import OneViewApplication
import Testing
import WebKit

extension OneViewApplicationLaunchIntegrationTests {
    @MainActor
    @Test func textViewChoiceSurvivesNavigationAndANewSession() async throws {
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
        window.contentView?.layoutSubtreeIfNeeded()
        let picker = try #require(modePicker(in: window.contentView))
        #expect(picker.selectedSegment == 0)
        picker.selectedSegment = 1
        let pickerAction = try #require(picker.action)
        #expect(NSApplication.shared.sendAction(pickerAction, to: picker.target, from: picker))
        try await waitUntil { text.viewMode == .source }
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
        viewMenu.performActionForItem(at: viewMenu.index(of: item))
        try await waitUntil { next.viewMode == .automatic }
        viewMenu.performActionForItem(at: viewMenu.index(of: item))
        try await waitUntil { next.viewMode == .source }
        try await checkColdSourceEditing(plain, source: raw, suite: suite)
        #expect(try Data(contentsOf: markdown) == Data(marked.utf8))
    }

    @MainActor
    private func modePicker(in view: NSView?) -> NSSegmentedControl? {
        if let picker = view as? NSSegmentedControl, picker.segmentCount == 2 { return picker }
        for child in view?.subviews ?? [] {
            if let picker = modePicker(in: child) { return picker }
        }
        return nil
    }

    @MainActor
    private func checkColdSourceEditing(_ url: URL, source: String, suite: String) async throws {
        let preferences = OneViewPreferences(defaults: UserDefaults(suiteName: suite))
        let viewer = ViewerModel(preferences: preferences)
        viewer.open(url)
        try await waitUntil { viewer.currentTextDocument?.url == url }
        let text = try #require(viewer.currentTextPresentation)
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
        viewer.selectTextViewMode(.automatic)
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
