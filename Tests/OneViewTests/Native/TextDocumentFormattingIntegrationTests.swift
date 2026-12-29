import AppKit
import Foundation
@testable import OneView
@testable import OneViewApplication
import SwiftUI
import Testing
import WebKit

@MainActor
@Suite(.serialized)
struct TextDocumentFormattingIntegrationTests {
    @Test("Formatting, undo and redo preserve the exact separators on disk")
    func mixedLineEndingsSurviveFormatting() async throws {
        let original = "a\nb\r\nc\nd"
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).md")
        try Data(original.utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let viewer = ViewerModel()
        viewer.open(file)
        defer { viewer.clearCommittedPresentation() }
        await viewer.loadingTask?.value
        let text = try #require(viewer.currentTextPresentation)
        let document = try #require(text.document)
        _ = try await MermaidDiagramIntegrationHarness.callAsync(
            text.inputState, "return String(window.OneViewDocumentBridge.selectAll());"
        )
        text.applyFormatting(.bold)
        let bold = "**\(original)**"
        for (command, expected) in [("", bold), ("undo", original), ("redo", bold)] {
            if !command.isEmpty {
                let success = try await MermaidDiagramIntegrationHarness.callAsync(
                    text.inputState, "return String(window.OneViewDocumentBridge.\(command)());"
                )
                #expect(success == "true")
            }
            try await waitUntil("formatting reaches Swift") { document.source == expected }
            #expect(await document.flush())
            #expect(try Data(contentsOf: file) == Data(expected.utf8))
        }
    }

    @Test("A removed CRLF remains undoable after switching a plain text heading to reading mode")
    func readingModePreservesDeletedSeparator() async throws {
        let original = "TITLE\nbody\r\n"
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).txt")
        try Data(original.utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let suite = "oneview-mode-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let viewer = ViewerModel(preferences: OneViewPreferences(defaults: defaults))
        viewer.preferences.textViewMode = .source
        viewer.open(file)
        defer { viewer.clearCommittedPresentation() }
        await viewer.loadingTask?.value
        let text = try #require(viewer.currentTextPresentation)
        let document = try #require(text.document)
        _ = try await MermaidDiagramIntegrationHarness.callAsync(text.inputState, """
        window.OneViewDocumentBridge.revealSource(11);
        return String(document.execCommand('delete', false, null));
        """)
        try await waitUntil("remove CRLF") { document.source == "TITLE\nbody" }
        viewer.toggleTextViewMode()
        try await waitUntil("reading mode confirmed") {
            text.viewMode == .automatic && viewer.preferences.textViewMode == .automatic
        }
        let restored = try await MermaidDiagramIntegrationHarness.callAsync(text.inputState, """
        const editor = document.querySelector('.cm-editor[data-oneview-view=automatic]');
        return String(!!editor && window.OneViewDocumentBridge.undo());
        """)
        #expect(restored == "true")
        try await waitUntil("restore CRLF") { document.source == original }
        #expect(await document.flush())
        #expect(try Data(contentsOf: file) == Data(original.utf8))
    }

    @Test("Only the last confirmed reading mode updates the preference")
    func rapidAndRejectedModeRequests() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).txt")
        try Data("TITLE\nbody\r\n".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let suite = "oneview-mode-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let viewer = ViewerModel(preferences: OneViewPreferences(defaults: defaults))
        viewer.preferences.textViewMode = .source
        viewer.open(file)
        defer { viewer.clearCommittedPresentation() }
        await viewer.loadingTask?.value
        let text = try #require(viewer.currentTextPresentation)
        viewer.toggleTextViewMode()
        #expect(viewer.preferences.textViewMode == .source)
        viewer.toggleTextViewMode()
        try await waitUntil("double toggle completes") { viewer.pendingTextMode == nil }
        #expect(text.viewMode == .source)
        #expect(viewer.preferences.textViewMode == .source)
        let mounted = try await MermaidDiagramIntegrationHarness.callAsync(text.inputState, """
        return document.querySelector('.cm-editor').dataset.oneviewView;
        """)
        #expect(mounted == "source")

        let coordinator = text.surface.coordinator
        let active = coordinator.activeDocumentID
        defer { coordinator.activeDocumentID = active }
        coordinator.activeDocumentID = UUID().uuidString
        viewer.toggleTextViewMode()
        try await waitUntil("bridge rejects stale document") { viewer.pendingTextMode == nil }
        #expect(text.viewMode == .source)
        #expect(viewer.preferences.textViewMode == .source)
    }

    @Test("Native formatting command changes the exact Markdown source in the one editor")
    func nativeFormattingCommandUsesTheActiveBridgeDocument() async throws {
        let fixture = try await FormattingFixture(
            source: "Format me",
            format: .markdown,
            fileExtension: "md"
        )
        defer { fixture.close() }

        _ = try await MermaidDiagramIntegrationHarness.callAsync(
            fixture.webView,
            "return String(window.OneViewDocumentBridge.selectAll());"
        )
        fixture.presentation.applyFormatting(.bold)
        try await waitUntil("bold source reaches the native document") {
            fixture.document.source == "**Format me**"
        }
        #expect(fixture.document.isModified)
        #expect(try await rendererSource(in: fixture.webView) == "**Format me**")

        _ = try await MermaidDiagramIntegrationHarness.callAsync(
            fixture.webView,
            "return String(window.OneViewDocumentBridge.selectAll());"
        )
        fixture.presentation.applyFormatting(.heading1)
        try await waitUntil("heading source reaches the native document") {
            fixture.document.source == "# **Format me**"
        }
        let active = try await MermaidDiagramIntegrationHarness.callAsync(fixture.webView, """
        const raw = document.querySelector('.oneview-source-block')?.textContent ?? '';
        document.querySelector('.cm-content').blur();
        return raw;
        """)
        #expect(active == "# **Format me**")
        #expect(try await headingUsesOnlyAuthoredUnderlines(in: fixture.webView))
        #expect(try await editorCount(in: fixture.webView) == 1)
    }

    @Test("Source-code documents never receive Markdown formatting")
    func sourceCodeKeepsItsExactSource() async throws {
        let source = "let value = 1"
        let fixture = try await FormattingFixture(
            source: source,
            format: .source(.swift),
            fileExtension: "swift"
        )
        defer { fixture.close() }

        #expect(!fixture.presentation.supportsMarkdownFormatting)
        fixture.presentation.applyFormatting(.bold)
        try await Task.sleep(for: .milliseconds(120))
        #expect(fixture.document.source == source)
        #expect(try await rendererSource(in: fixture.webView) == source)
    }

    @Test("Rapid formatting commands serialize through the active editor")
    func rapidFormattingCommandsKeepOneExactSource() async throws {
        let fixture = try await FormattingFixture(
            source: "Format me",
            format: .markdown,
            fileExtension: "md"
        )
        defer { fixture.close() }

        _ = try await MermaidDiagramIntegrationHarness.callAsync(
            fixture.webView,
            "return String(window.OneViewDocumentBridge.selectAll());"
        )
        fixture.presentation.applyFormatting(.bold)
        fixture.presentation.applyFormatting(.italic)
        try await waitUntil("both formatting commands reach the native document") {
            fixture.document.source == "***Format me***"
        }
        #expect(try await rendererSource(in: fixture.webView) == "***Format me***")
        #expect(try await editorCount(in: fixture.webView) == 1)
    }

    private func rendererSource(in webView: WKWebView) async throws -> String {
        try await MermaidDiagramIntegrationHarness.callAsync(
            webView,
            "return window.OneViewDocumentBridge.inspect().source;"
        )
    }

    private func editorCount(in webView: WKWebView) async throws -> Int {
        let value = try await MermaidDiagramIntegrationHarness.callAsync(
            webView,
            "return String(window.OneViewDocumentBridge.inspect().cmEditorCount);"
        )
        return try #require(Int(value))
    }

    private func headingUsesOnlyAuthoredUnderlines(in webView: WKWebView) async throws -> Bool {
        let value = try await MermaidDiagramIntegrationHarness.callAsync(
            webView,
            """
            const line = document.querySelector('.oneview-heading-1');
            return String([...line.querySelectorAll('span:not(.oneview-reference)')]
              .every(element => getComputedStyle(element).textDecorationLine === 'none'));
            """
        )
        return value == "true"
    }

    private func waitUntil(
        _ description: String,
        condition: () -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(3))
        while clock.now < deadline {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("Timed out waiting for \(description)")
    }
}

@MainActor
private final class FormattingFixture {
    let presentation: TextPresentationController
    let document: EditableTextDocument
    let window: NSWindow
    let webView: WKWebView

    init(
        source: String,
        format: TextDocumentFormat,
        fileExtension: String
    ) async throws {
        presentation = TextPresentationController()
        document = EditableTextDocument(
            url: FileManager.default.temporaryDirectory
                .appendingPathComponent("oneview-formatting-\(UUID().uuidString).\(fileExtension)"),
            format: format,
            source: source,
            writer: { _, _ in }
        )
        window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 760, height: 620),
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        try await presentation.prepareReplacement(document)
        try await presentation.commitPreparedReplacement(document)
        let controller = NSHostingController(
            rootView: TextDocumentCanvas(presentation: presentation)
        )
        window.contentViewController = controller
        NativeTestApplication.order(window)
        window.contentView?.layoutSubtreeIfNeeded()
        webView = try #require(Self.findWebView(in: controller.view))
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "formatting fixture"
        ) { $0.source == source }
    }

    func close() {
        presentation.invalidate()
        window.orderOut(nil)
    }

    private static func findWebView(in view: NSView) -> WKWebView? {
        if let webView = view as? WKWebView { return webView }
        return view.subviews.lazy.compactMap(findWebView).first
    }
}
