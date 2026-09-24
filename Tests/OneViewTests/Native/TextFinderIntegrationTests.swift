import AppKit
import Foundation
@testable import OneView
@testable import OneViewApplication
import SwiftUI
import Testing
import WebKit

struct TextFinderIntegrationTests {
    @MainActor
    @Test func everyTextFormatUsesCodeMirrorSearchAcrossVirtualizedContent() async throws {
        let source = String(repeating: "обычная строка\n", count: 70000) + "невидимый хамелеон"
        let document = EditableTextDocument(
            url: FileManager.default.temporaryDirectory.appendingPathComponent("finder-plain.txt"),
            format: .source(.plain),
            source: source
        )
        let (window, webView) = try await MermaidDiagramIntegrationHarness.hostedWindow(for: document)
        defer { window.orderOut(nil) }
        _ = try await MermaidDiagramIntegrationHarness.waitForState(webView, description: "large text commit") {
            $0.source == source
        }
        let textWebView = try #require(webView as? TextDocumentWebView)
        let finder = try #require(textWebView.textFinder)
        #expect(try await editorCount(in: webView) == "1")

        textWebView.performTextFinderAction(nil)
        finder.query = "невидимый хамелеон"
        finder.findNext()
        try await waitUntil("offscreen CodeMirror match") {
            await (try? selectedText(in: webView)) == "невидимый хамелеон"
        }
        #expect(finder.hasMatch)
        #expect(try await editorSearchPanelCount(in: webView) == "0")

        finder.query = "динозавр"
        finder.findNext()
        try await waitUntil("missing query reported") { !finder.hasMatch }
        finder.close()
        #expect(!finder.isVisible)
    }

    @MainActor
    @Test func editMenuUsesTheDocumentOwnerAndRetainsResponderFallback() throws {
        var fallback: Selector?
        let controller = OneViewMenuController(
            viewer: ViewerModel(), controls: ViewerControls(),
            sendApplicationAction: { action, target, _ in
                fallback = action
                #expect(target == nil)
                return true
            }
        )
        let menu = controller.makeMainMenu()
        let editMenu = try #require(
            menu.item(withTitle: OneViewL10n.string("menu.edit"))?.submenu
        )
        let find = try #require(
            editMenu.items.first { $0.title == OneViewL10n.string("menu.edit.find") }
        )

        #expect(find.keyEquivalent == "f")
        #expect(find.keyEquivalentModifierMask == .command)
        #expect(find.action == #selector(OneViewMenuController.findInDocument(_:)))
        #expect(find.target === controller)
        #expect(find.tag == NSTextFinder.Action.showFindInterface.rawValue)
        controller.perform(find.action, with: find)
        #expect(fallback == #selector(NSResponder.performTextFinderAction(_:)))
    }

    @MainActor
    private func selectedText(in webView: WKWebView) async throws -> String {
        try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            "window.OneViewDocumentBridge.inspect().editor.selectedText"
        )
    }

    @MainActor
    private func editorCount(in webView: WKWebView) async throws -> String {
        try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            "String(document.querySelectorAll('.cm-editor').length)"
        )
    }

    @MainActor
    private func editorSearchPanelCount(in webView: WKWebView) async throws -> String {
        try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            "String(document.querySelectorAll('.cm-panel.cm-search').length)"
        )
    }

    @MainActor
    private func waitUntil(
        _ description: String,
        timeout: Duration = .seconds(4),
        condition: () async -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("Timed out waiting for \(description)")
    }
}
