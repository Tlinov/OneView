import AppKit
import Foundation
@testable import Imagen
import SwiftUI
import Testing
import WebKit

@MainActor
struct MarkdownRejectedNavigationTests {
    @Test("An editor-owned commit remains the visible resource owner across a rejected navigation")
    func rejectedDocumentEditsTheIncomingModel() async throws {
        let fixture = try MarkdownRejectedNavigationFixture()
        defer { fixture.remove() }
        let harness = try await MarkdownRejectedNavigationHarness(document: fixture.firstDocument)
        defer { harness.close() }

        let firstState = try await harness.waitForSource(
            fixture.firstDocument.source,
            description: "stable outgoing document"
        )
        harness.navigate(to: fixture.secondDocument)
        try await harness.waitForRejectedDocument()
        try await harness.editRejectedDiagram(as: "```mermaid\nflowchart LR\n  Q --> Fixed\n```")
        try await harness.rerenderRejectedImageLocally()

        let resolvedImageURL = try await harness.localImageURL()
        try await harness.finishEditing()
        let correctedSource = fixture.secondDocument.source
        let correctedState = try await harness.waitForSource(
            correctedSource,
            description: "corrected incoming document"
        )

        harness.navigate(to: fixture.thirdDocument)
        try await harness.waitForRejectedDocument()
        try await harness.forceReloadVisibleImage()

        #expect(resolvedImageURL.standardizedFileURL == fixture.imageURL.standardizedFileURL)
        #expect(fixture.firstDocument.source == "# First")
        #expect(correctedState.documentID != firstState.documentID)
        #expect(fixture.thirdDocument.source.contains("not-a-real-diagram"))
    }
}

@MainActor
private final class MarkdownRejectedNavigationHarness {
    private let input: MarkdownRejectedPreviewInput
    private let window: NSWindow
    private let webView: WKWebView

    init(document: EditableTextDocument) async throws {
        let input = MarkdownRejectedPreviewInput(document: document)
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 860, height: 620),
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.contentViewController = NSHostingController(
            rootView: MarkdownRejectedPreviewHarness(input: input)
        )
        window.orderFrontRegardless()
        self.input = input
        self.window = window
        webView = try await Self.waitForWebView(in: #require(window.contentView))
    }

    func navigate(to document: EditableTextDocument) {
        input.document = document
    }

    func waitForSource(_ source: String, description: String) async throws -> MarkdownRendererState {
        let state = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: description
        ) { $0.source == source && $0.lastError == nil && !$0.pending }
        let documentID = try await evaluate("window.ImagenDocumentBridge.inspect().documentID")
        return MarkdownRendererState(
            documentID: documentID,
            committedRevision: state.committedRevision
        )
    }

    func waitForRejectedDocument() async throws {
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "rejected incoming document"
        ) { $0.lastError != nil }
    }

    func editRejectedDiagram(as source: String) async throws {
        _ = try await evaluate(
            "document.querySelector('#document-error:not([hidden]) button')?.click(); 'editing'"
        )
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "lazy editor for the rejected diagram"
        ) { $0.editorBlockIndex != nil }
        _ = try await evaluate(
            "window.ImagenDocumentBridge.replaceActiveSource(\(Self.javaScriptString(source))); 'fixed'"
        )
        try await waitUntil("incoming document model receives the edit") { [input] in
            input.document.source.contains("flowchart LR")
                && !input.document.source.contains("not-a-real-diagram")
        }
    }

    func localImageURL() async throws -> URL {
        try await waitUntil("incoming local image") { [webView] in
            let width = try? await MermaidDiagramIntegrationHarness.evaluate(
                webView,
                "String(document.querySelector('#document img[alt=\"Local pixel\"]')?.naturalWidth || 0)"
            )
            return width == "1"
        }
        let source = try await evaluate(
            "document.querySelector('#document img[alt=\"Local pixel\"]')?.src || ''"
        )
        let resourceURL = try #require(URL(string: source))
        let localURLString = try #require(
            URLComponents(url: resourceURL, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "url" })?.value
        )
        return try #require(URL(string: localURLString))
    }

    func rerenderRejectedImageLocally() async throws {
        _ = try await evaluate("window.ImagenDocumentBridge.setEditingEnabled(false); 'disabled'")
        _ = try await evaluate("window.ImagenDocumentBridge.setEditingEnabled(true); 'enabled'")
        _ = try await MermaidDiagramIntegrationHarness.beginEditing(webView, blockIndex: 1, selectionOffset: 0)
        let source = "![Local pixel](pixel.png \"Local\")"
        _ = try await evaluate(
            "window.ImagenDocumentBridge.replaceActiveSource(\(Self.javaScriptString(source))); 'changed'"
        )
        try await waitUntil("incoming image edit reaches the model") { [input] in
            input.document.source.contains("pixel.png \"Local\"")
        }
        _ = try await MermaidDiagramIntegrationHarness.beginEditing(webView, blockIndex: 0, selectionOffset: 0)
    }

    func finishEditing() async throws {
        _ = try await evaluate("window.ImagenDocumentBridge.finishEditing(); 'finishing'")
    }

    func forceReloadVisibleImage() async throws {
        _ = try await evaluate(
            """
            (() => {
              const source = document.querySelector('#document img[alt="Local pixel"]')?.src;
              if (!source) return 'missing';
              const url = new URL(source);
              url.searchParams.set('probe', String(Date.now()));
              const probe = new Image();
              window.__imagenResourceProbe = 'pending';
              probe.onload = () => { window.__imagenResourceProbe = `loaded:${probe.naturalWidth}`; };
              probe.onerror = () => { window.__imagenResourceProbe = 'failed'; };
              probe.src = url.href;
              return 'started';
            })()
            """
        )
        try await waitUntil("preserved document resource refetch") { [webView] in
            let result = try? await MermaidDiagramIntegrationHarness.evaluate(
                webView,
                "String(window.__imagenResourceProbe || '')"
            )
            return result == "loaded:1"
        }
    }

    func close() {
        window.orderOut(nil)
    }

    private func evaluate(_ script: String) async throws -> String {
        try await MermaidDiagramIntegrationHarness.evaluate(webView, script)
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

    private static func waitForWebView(
        in view: NSView,
        timeout: Duration = .seconds(2)
    ) async throws -> WKWebView {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            view.layoutSubtreeIfNeeded()
            if let webView = findWebView(in: view) { return webView }
            try await Task.sleep(for: .milliseconds(20))
        }
        return try #require(findWebView(in: view))
    }

    private static func findWebView(in view: NSView) -> WKWebView? {
        if let webView = view as? WKWebView { return webView }
        return view.subviews.lazy.compactMap(findWebView).first
    }

    private static func javaScriptString(_ value: String) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: value, options: .fragmentsAllowed)
        return try #require(String(data: data, encoding: .utf8))
    }
}

@MainActor
private final class MarkdownRejectedPreviewInput: ObservableObject {
    @Published var document: EditableTextDocument

    init(document: EditableTextDocument) {
        self.document = document
    }
}

private struct MarkdownRejectedPreviewHarness: View {
    @ObservedObject var input: MarkdownRejectedPreviewInput

    var body: some View {
        MarkdownRejectedDocumentPreview(document: input.document)
    }
}

private struct MarkdownRejectedDocumentPreview: View {
    @ObservedObject var document: EditableTextDocument

    var body: some View {
        MarkdownDocumentPreview(
            source: document.source,
            editingProfile: .markdown,
            documentURL: document.url,
            isEditable: true,
            replaceSource: document.replaceSource
        )
    }
}

@MainActor
private final class MarkdownRejectedNavigationFixture {
    let root: URL
    let imageURL: URL
    let firstDocument: EditableTextDocument
    let secondDocument: EditableTextDocument
    let thirdDocument: EditableTextDocument

    init() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("imagen-markdown-rejected-context-\(UUID().uuidString)", isDirectory: true)
        let firstDirectory = root.appendingPathComponent("first", isDirectory: true)
        let secondDirectory = root.appendingPathComponent("second", isDirectory: true)
        let thirdDirectory = root.appendingPathComponent("third", isDirectory: true)
        try FileManager.default.createDirectory(at: firstDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: secondDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: thirdDirectory, withIntermediateDirectories: true)
        let imageURL = secondDirectory.appendingPathComponent("pixel.png")
        let png = try #require(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        try png.write(to: imageURL)

        self.root = root
        self.imageURL = imageURL
        firstDocument = EditableTextDocument(
            url: firstDirectory.appendingPathComponent("document.md"),
            format: .markdown,
            source: "# First"
        )
        secondDocument = EditableTextDocument(
            url: secondDirectory.appendingPathComponent("document.md"),
            format: .markdown,
            source: """
            # Second

            ![Local pixel](pixel.png)

            ```mermaid
            not-a-real-diagram
              broken syntax
            ```
            """
        )
        thirdDocument = EditableTextDocument(
            url: thirdDirectory.appendingPathComponent("document.md"),
            format: .markdown,
            source: """
            # Third

            ```mermaid
            not-a-real-diagram
              still broken
            ```
            """
        )
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }
}

private struct MarkdownRendererState {
    let documentID: String
    let committedRevision: Int
}
