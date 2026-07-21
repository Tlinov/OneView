import AppKit
import Foundation
@testable import Imagen
import SwiftUI
import Testing
import WebKit

struct TextFinderIntegrationTests {
    @MainActor
    @Test func plainTextEditorJoinsTheSystemTextFinder() async throws {
        let document = EditableTextDocument(
            url: FileManager.default.temporaryDirectory.appendingPathComponent("finder-plain.txt"),
            format: .plainText(language: nil),
            source: "первая строка\nвторая строка\nискомое слово"
        )
        let controller = NSHostingController(rootView: TextDocumentCanvas(document: document))
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 640, height: 480),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        defer { window.orderOut(nil) }
        window.contentViewController = controller
        window.orderFrontRegardless()
        try await Task.sleep(for: .milliseconds(60))
        window.contentView?.layoutSubtreeIfNeeded()

        let textView = try #require(findTextView(in: controller.view))
        #expect(textView.usesFindBar)
        #expect(textView.isIncrementalSearchingEnabled)
        #expect(window.firstResponder === textView)
    }

    @MainActor
    @Test func markdownFinderOpensSearchesAndClosesOverTheRenderedDocument() async throws {
        let document = EditableTextDocument(
            url: FileManager.default.temporaryDirectory.appendingPathComponent("finder.md"),
            format: .markdown,
            source: "# Заголовок\n\nПервый абзац с обычным текстом.\n\nВторой абзац содержит хамелеона в конце."
        )
        let (window, webView) = try await MermaidDiagramIntegrationHarness.hostedWindow(for: document)
        defer { window.orderOut(nil) }
        _ = try await MermaidDiagramIntegrationHarness.waitForState(webView, description: "document commit") {
            $0.commitCount >= 1
        }
        let markdownWebView = try #require(webView as? NavigationAwareMarkdownWebView)

        markdownWebView.performTextFinderAction(nil)
        #expect(markdownWebView.textFinder.isVisible)

        markdownWebView.textFinder.query = "хамелеона"
        markdownWebView.textFinder.findNext()
        let selection = try await waitForSelection(webView, expected: "хамелеона")
        #expect(selection == "хамелеона")
        #expect(markdownWebView.textFinder.hasMatch)

        markdownWebView.textFinder.query = "динозавра"
        markdownWebView.textFinder.findNext()
        try await waitUntil("missing query reported") { !markdownWebView.textFinder.hasMatch }

        markdownWebView.textFinder.close()
        #expect(!markdownWebView.textFinder.isVisible)
        #expect(markdownWebView.subviews.allSatisfy { !($0 is NSHostingView<MarkdownFindBar>) })
    }

    @MainActor
    @Test func editMenuRoutesFindThroughTheResponderChain() throws {
        let menu = ImagenMenuController(viewer: ViewerModel(), controls: ViewerControls()).makeMainMenu()
        let editMenu = try #require(menu.item(withTitle: "Правка")?.submenu)
        let find = try #require(editMenu.items.first { $0.title == "Найти…" })

        #expect(find.keyEquivalent == "f")
        #expect(find.keyEquivalentModifierMask == .command)
        #expect(find.action == #selector(NSResponder.performTextFinderAction(_:)))
        #expect(find.target == nil)
        #expect(find.tag == NSTextFinder.Action.showFindInterface.rawValue)
    }

    @MainActor
    private func waitForSelection(_ webView: WKWebView, expected: String) async throws -> String {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(3))
        var last = ""
        while clock.now < deadline {
            last = try await MermaidDiagramIntegrationHarness.evaluate(
                webView,
                "window.getSelection().toString()"
            )
            if last == expected { return last }
            try await Task.sleep(for: .milliseconds(20))
        }
        return last
    }

    @MainActor
    private func waitUntil(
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

    @MainActor
    private func findTextView(in view: NSView) -> NSTextView? {
        if let textView = view as? NSTextView { return textView }
        for subview in view.subviews {
            if let found = findTextView(in: subview) { return found }
        }
        return nil
    }
}
