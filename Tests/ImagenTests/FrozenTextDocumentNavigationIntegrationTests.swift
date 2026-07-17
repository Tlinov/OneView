import AppKit
import Foundation
@testable import Imagen
import SwiftUI
import Testing
import WebKit

@MainActor
struct FrozenTextNavigationTests {
    @Test("A visible plain-text document becomes read-only before its replacement loads")
    func plainTextEditorFreezesWithItsDocument() async throws {
        let fixture = try FrozenTextNavigationFixture(fileExtension: "txt")
        defer { fixture.remove() }
        let loader = GatedTextDocumentLoader(blockedURL: fixture.secondURL)
        let viewer = ViewerModel(textDocumentLoader: { try await loader.load($0) })
        viewer.open(fixture.firstURL)
        try await waitUntil("first plain-text document") {
            viewer.currentFrozenTextDocument?.url == fixture.firstURL && viewer.catalog.count == 2
        }
        let firstDocument = try #require(viewer.currentFrozenTextDocument)
        let window = makeWindow(viewer: viewer)
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        let textView = try await waitForTextView(in: #require(window.contentView))
        textView.setSelectedRange(NSRange(location: textView.string.utf16.count, length: 0))
        window.makeFirstResponder(textView)

        viewer.showNext()
        try await waitUntil("frozen plain-text editor") {
            let isBlocked = await loader.isBlocked
            return !firstDocument.acceptsEdits && !textView.isEditable && isBlocked
        }
        let keyEvent = try #require(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            characters: "x",
            charactersIgnoringModifiers: "x",
            isARepeat: false,
            keyCode: 7
        ))
        textView.keyDown(with: keyEvent)

        #expect(window.firstResponder !== textView)
        #expect(textView.string == fixture.firstSource)
        #expect(firstDocument.source == fixture.firstSource)
        #expect(try String(contentsOf: fixture.firstURL, encoding: .utf8) == fixture.firstSource)

        await loader.release()
        try await waitUntil("second plain-text document") {
            viewer.currentFrozenTextDocument?.url == fixture.secondURL
        }
    }

    @Test("A visible Markdown editor freezes until the incoming document commits")
    func markdownEditorFreezesAcrossAtomicNavigation() async throws {
        let fixture = try FrozenTextNavigationFixture(fileExtension: "md")
        defer { fixture.remove() }
        let loader = GatedTextDocumentLoader(blockedURL: fixture.secondURL)
        let viewer = ViewerModel(textDocumentLoader: { try await loader.load($0) })
        viewer.open(fixture.firstURL)
        try await waitUntil("first Markdown document") {
            viewer.currentFrozenTextDocument?.url == fixture.firstURL && viewer.catalog.count == 2
        }
        let firstDocument = try #require(viewer.currentFrozenTextDocument)
        let window = makeWindow(viewer: viewer)
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        let webView = try await waitForWebView(in: #require(window.contentView))
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "first editable Markdown document"
        ) { $0.source == fixture.firstSource }
        _ = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            "window.ImagenDocumentBridge.beginEditing(0); 'editing'"
        )

        viewer.showNext()
        try await waitUntil("frozen Markdown editor") {
            let isBlocked = await loader.isBlocked
            let editorIsFrozen = await markdownEditorIsFrozen(in: webView)
            return !firstDocument.acceptsEdits && isBlocked && editorIsFrozen
        }
        let rejectedInput = try await attemptLateMarkdownInput(in: webView)

        #expect(rejectedInput == "disabled|\(fixture.firstSource)")
        #expect(firstDocument.source == fixture.firstSource)
        #expect(try String(contentsOf: fixture.firstURL, encoding: .utf8) == fixture.firstSource)

        await loader.release()
        try await waitUntil("second Markdown document") {
            viewer.currentFrozenTextDocument?.url == fixture.secondURL
        }
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "incoming Markdown document commit"
        ) { $0.source == fixture.secondSource && !$0.pending }
        let incomingEditorState = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            "String(window.ImagenDocumentBridge.inspect().editor.isEditable)"
        )
        #expect(incomingEditorState == "true")
    }

    private func markdownEditorIsFrozen(in webView: WKWebView) async -> Bool {
        let state = try? await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            "JSON.stringify(window.ImagenDocumentBridge.inspect().editor)"
        )
        return state?.contains(#""isEditable":false"#) == true
            && state?.contains(#""status":"idle""#) == true
    }

    private func attemptLateMarkdownInput(in webView: WKWebView) async throws -> String {
        try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            """
            (() => {
              const bridge = window.ImagenDocumentBridge;
              const attempt = bridge.beginEditing(0);
              bridge.replaceActiveSource('# Late input');
              return `${attempt.status}|${bridge.inspect().source}`;
            })()
            """
        )
    }

    private func makeWindow(viewer: ViewerModel) -> NSWindow {
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 720, height: 480),
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.contentViewController = NSHostingController(
            rootView: ViewerScreen(
                viewer: viewer,
                controls: ViewerControls(),
                resizeWindow: { _ in false },
                didAppear: {}
            )
            .environmentObject(viewer)
        )
        return window
    }

    private func waitForTextView(in view: NSView) async throws -> NSTextView {
        try await waitForView(in: view, find: findTextView)
    }

    private func waitForWebView(in view: NSView) async throws -> WKWebView {
        try await waitForView(in: view, find: findWebView)
    }

    private func waitForView<View: NSView>(
        in root: NSView,
        timeout: Duration = .seconds(2),
        find: (NSView) -> View?
    ) async throws -> View {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            root.layoutSubtreeIfNeeded()
            if let view = find(root) { return view }
            try await Task.sleep(for: .milliseconds(20))
        }
        return try #require(find(root))
    }

    private func findTextView(in view: NSView) -> NSTextView? {
        if let textView = view as? NSTextView { return textView }
        return view.subviews.lazy.compactMap(findTextView).first
    }

    private func findWebView(in view: NSView) -> WKWebView? {
        if let webView = view as? WKWebView { return webView }
        return view.subviews.lazy.compactMap(findWebView).first
    }

    private func waitUntil(
        _ description: String,
        timeout: Duration = .seconds(3),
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

private actor GatedTextDocumentLoader {
    private let blockedURL: URL
    private var continuation: CheckedContinuation<Void, Never>?
    private(set) var isBlocked = false

    init(blockedURL: URL) {
        self.blockedURL = blockedURL
    }

    func load(_ url: URL) async throws -> (TextDocumentFormat, String) {
        if url.standardizedFileURL == blockedURL.standardizedFileURL {
            await withCheckedContinuation { continuation in
                isBlocked = true
                self.continuation = continuation
            }
        }
        return try await TextDocumentLoader.load(url)
    }

    func release() {
        continuation?.resume()
        continuation = nil
        isBlocked = false
    }
}

private final class FrozenTextNavigationFixture {
    let directory: URL
    let firstSource: String
    let secondSource: String
    let firstURL: URL
    let secondURL: URL

    init(fileExtension: String) throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("imagen-frozen-text-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        firstSource = fileExtension == "md" ? "# First document" : "First document"
        secondSource = fileExtension == "md" ? "# Second document" : "Second document"
        firstURL = directory.appendingPathComponent("01.\(fileExtension)")
        secondURL = directory.appendingPathComponent("02.\(fileExtension)")
        try Data(firstSource.utf8).write(to: firstURL)
        try Data(secondSource.utf8).write(to: secondURL)
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }
}

private extension ViewerModel {
    var currentFrozenTextDocument: EditableTextDocument? {
        guard case let .text(_, document) = state else { return nil }
        return document
    }
}
