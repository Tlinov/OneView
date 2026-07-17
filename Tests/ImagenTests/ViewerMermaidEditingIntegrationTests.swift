import AppKit
import Foundation
@testable import Imagen
import SwiftUI
import Testing
import WebKit

@MainActor
struct ViewerMermaidEditingIntegrationTests {
    @Test("A malformed Mermaid editor envelope is rolled back before navigation")
    func malformedEditorEnvelopeCannotEscapeIntoTheModelOrFile() async throws {
        let fixture = try MermaidEditingFixture()
        defer { fixture.remove() }
        let viewer = ViewerModel()
        viewer.open(fixture.diagramURL)
        try await waitUntil("Mermaid document and folder catalog") {
            viewer.currentMermaidDocument?.url == fixture.diagramURL && viewer.catalog.count == 2
        }
        let document = try #require(viewer.currentMermaidDocument)
        let validEnvelope = try #require(document.documentSource)
        let (window, webView) = try await makeViewerWindow(for: viewer)
        defer { window.orderOut(nil) }
        let initial = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "initial Mermaid document"
        ) { $0.source == validEnvelope && !$0.pending }

        let malformedEnvelope = "```mermaid\nflowchart LR\n  Start --> Broken"
        let editorRevision = try await postSourceChange(
            in: webView,
            with: malformedEnvelope
        )
        let restored = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "valid Mermaid envelope rollback"
        ) {
            $0.source == validEnvelope
                && $0.committedRevision > editorRevision
                && !$0.pending
        }

        #expect(editorRevision > initial.committedRevision)
        #expect(restored.lastError == nil)
        #expect(document.source == fixture.diagramSource)
        #expect(document.saveState == .saved)
        #expect(try String(contentsOf: fixture.diagramURL, encoding: .utf8) == fixture.diagramSource)

        viewer.showNext()
        try await waitUntil("navigation after rejected Mermaid edit") {
            viewer.currentMermaidDocument?.url == fixture.nextURL
        }
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "document after rejected Mermaid edit"
        ) { $0.source == fixture.nextSource && !$0.pending }

        #expect(try String(contentsOf: fixture.diagramURL, encoding: .utf8) == fixture.diagramSource)
    }

    @Test("A standalone Mermaid editor exposes authored source without its Markdown envelope")
    func standaloneEditorPreservesTheStructuralEnvelope() async throws {
        let fixture = try MermaidEditingFixture()
        defer { fixture.remove() }
        let viewer = ViewerModel()
        viewer.open(fixture.diagramURL)
        try await waitUntil("standalone Mermaid document") {
            viewer.currentMermaidDocument?.url == fixture.diagramURL
        }
        let document = try #require(viewer.currentMermaidDocument)
        let (window, webView) = try await makeViewerWindow(for: viewer)
        defer { window.orderOut(nil) }
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "initial standalone Mermaid document"
        ) { $0.source == document.documentSource && !$0.pending }

        let editorJSON = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            "JSON.stringify(window.ImagenDocumentBridge.beginEditing(0))"
        )
        let editor = try #require(
            try JSONSerialization.jsonObject(with: Data(editorJSON.utf8)) as? [String: Any]
        )
        #expect(editor["status"] as? String == "editing")
        #expect(editor["source"] as? String == fixture.diagramSource)

        let replacement = "flowchart TB\n  Начало --> Готово"
        let encodedReplacement = try javaScriptString(replacement)
        _ = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            """
            (() => {
              const bridge = window.ImagenDocumentBridge;
              bridge.replaceActiveSource(\(encodedReplacement));
              bridge.finishEditing();
              return 'started';
            })()
            """
        )
        try await waitUntil("raw Mermaid source in the model") {
            document.source == replacement
        }
        let committed = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "standalone Mermaid editor commit"
        ) { $0.source == document.documentSource && !$0.pending }

        #expect(committed.source.hasPrefix("```mermaid\n"))
        #expect(committed.source.hasSuffix("\n```"))
        #expect(!document.source.contains("```"))
    }

    private func postSourceChange(in webView: WKWebView, with source: String) async throws -> Int {
        let source = try javaScriptString(source)
        let revision = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            """
            (() => {
              const bridge = window.ImagenDocumentBridge;
              const state = bridge.inspect();
              const revision = state.committedRevision + 1;
              window.webkit.messageHandlers.imagenDocument.postMessage({
                kind: 'sourceChanged',
                documentID: state.documentID,
                revision,
                source: \(source),
                visibleDocumentID: state.visibleDocumentID,
                visibleGeneration: state.visibleGeneration
              });
              return String(revision);
            })()
            """
        )
        return try #require(Int(revision))
    }

    private func makeViewerWindow(for viewer: ViewerModel) async throws -> (NSWindow, WKWebView) {
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 860, height: 620),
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
        window.orderFrontRegardless()
        return try await (window, waitForWebView(in: #require(window.contentView)))
    }

    private func waitForWebView(in view: NSView) async throws -> WKWebView {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(2))
        while clock.now < deadline {
            view.layoutSubtreeIfNeeded()
            if let webView = findWebView(in: view) { return webView }
            try await Task.sleep(for: .milliseconds(20))
        }
        return try #require(findWebView(in: view))
    }

    private func findWebView(in view: NSView) -> WKWebView? {
        if let webView = view as? WKWebView { return webView }
        return view.subviews.lazy.compactMap(findWebView).first
    }

    private func waitUntil(
        _ description: String,
        timeout: Duration = .seconds(3),
        condition: @escaping @MainActor () -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while !condition(), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        if !condition() {
            Issue.record("Timed out waiting for \(description)")
        }
    }

    private func javaScriptString(_ value: String) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: value, options: .fragmentsAllowed)
        return try #require(String(data: data, encoding: .utf8))
    }
}

private struct MermaidEditingFixture {
    let directory: URL
    let diagramSource = "flowchart LR\n  Start --> Done"
    let nextSource = "# Next document"

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("imagen-mermaid-editing-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(diagramSource.utf8).write(to: diagramURL)
        try Data(nextSource.utf8).write(to: nextURL)
    }

    var diagramURL: URL {
        directory.appendingPathComponent("01.mmd")
    }

    var nextURL: URL {
        directory.appendingPathComponent("02.md")
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }
}

private extension ViewerModel {
    var currentMermaidDocument: EditableTextDocument? {
        guard case let .text(_, document) = state else { return nil }
        return document
    }
}
