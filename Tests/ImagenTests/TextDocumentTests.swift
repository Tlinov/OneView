import Foundation
@testable import Imagen
import Testing

struct TextDocumentTests {
    @Test func detectsRenderedAndSourceTextFormats() {
        #expect(TextDocumentFormat.detect(URL(fileURLWithPath: "/tmp/readme.md")) == .markdown)
        #expect(TextDocumentFormat.detect(URL(fileURLWithPath: "/tmp/flow.mmd")) == .mermaid)
        #expect(
            TextDocumentFormat.detect(URL(fileURLWithPath: "/tmp/data.json"))
                == .plainText(language: "JSON")
        )
        #expect(
            MediaFormatPolicy.kind(for: URL(fileURLWithPath: "/tmp/source.ts"))
                == .text(.plainText(language: "TypeScript"))
        )
        #expect(MediaFormatPolicy.accepts(URL(fileURLWithPath: "/tmp/notes.txt")))
    }

    @MainActor
    @Test func mermaidFilesBecomeRenderedMarkdownDocuments() throws {
        let document = EditableTextDocument(
            url: URL(fileURLWithPath: "/tmp/flow.mmd"),
            format: .mermaid,
            source: "graph TD; A-->B"
        )

        #expect(try #require(document.documentSource).contains("```mermaid"))
    }

    @MainActor
    @Test func renderedMermaidEditsReturnToTheSourceDocument() {
        let document = EditableTextDocument(
            url: URL(fileURLWithPath: "/tmp/flow.mmd"),
            format: .mermaid,
            source: "graph TD; A-->B"
        )

        let accepted = document.replaceDocumentSource("```mermaid\ngraph LR; Start-->Done\n```")

        #expect(accepted)
        #expect(document.source == "graph LR; Start-->Done")
        #expect(document.isModified)
    }

    @MainActor
    @Test func malformedMermaidDocumentEnvelopeIsRejectedWithoutMutation() {
        let document = EditableTextDocument(
            url: URL(fileURLWithPath: "/tmp/flow.mmd"),
            format: .mermaid,
            source: "graph TD; A-->B"
        )

        let accepted = document.replaceDocumentSource("```mermaid\ngraph LR; A-->B")

        #expect(!accepted)
        #expect(document.source == "graph TD; A-->B")
        #expect(document.saveState == .saved)
    }

    @Test func documentShellOwnsNoMarkdownPayloadOrEagerOfficialRenderer() throws {
        let html = try MarkdownDocumentHTML.shell()

        #expect(html.contains("ImagenDocumentBridge"))
        #expect(html.contains("MermaidDiagramRenderer"))
        #expect(html.contains("imagen-renderer://assets/beautiful-mermaid-worker.min.js"))
        #expect(html.contains("imagen-renderer://assets/mermaid.min.js"))
        #expect(html.utf8.count < 800_000)
        #expect(!html.contains("mermaid.run"))
        #expect(!html.contains("window.injected=true"))
    }

    @MainActor
    @Test func editsAndAtomicallySavesTheSourceDocument() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("imagen-text-\(UUID().uuidString).md")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("# Before".utf8).write(to: url)

        let loaded = try await TextDocumentLoader.loadDocument(url)
        let document = EditableTextDocument(
            url: url,
            format: loaded.format,
            source: loaded.source,
            fileSnapshot: loaded.fileSnapshot
        )
        document.replaceSource("# After")
        document.save()
        try await waitUntil { document.saveState == .saved }

        #expect(try String(contentsOf: url, encoding: .utf8) == "# After")
    }

    @MainActor
    @Test func mermaidEditorReusesItsValidatedEnvelopeInsteadOfRewrappingEveryEdit() throws {
        let document = EditableTextDocument(
            url: URL(fileURLWithPath: "/tmp/flow.mmd"),
            format: .mermaid,
            source: "graph TD\nA[```] --> B"
        )
        let initial = try #require(document.markdownPresentation)
        let replacement = try #require(initial.editingProfile.bridgePayload["documentPrefix"])
            + "graph LR\nStart --> Done"
            + initial.editingProfile.bridgePayload["documentSuffix"]!

        #expect(document.replaceDocumentSource(replacement))
        #expect(document.source == "graph LR\nStart --> Done")
        #expect(document.documentSource == replacement)
        #expect(document.markdownPresentation?.editingProfile == initial.editingProfile)
    }

    @MainActor
    @Test func viewerOpensMarkdownThroughTheTextDocumentOwner() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("imagen-viewer-\(UUID().uuidString).md")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("# Document".utf8).write(to: url)

        let viewer = ViewerModel()
        viewer.open(url)
        try await waitUntil {
            if case .text = viewer.state { return true }
            return false
        }

        guard case let .text(asset, document) = viewer.state else {
            Issue.record("Viewer did not open Markdown as an editable text document")
            return
        }
        #expect(asset.url == url)
        #expect(document.source == "# Document")
    }

    @MainActor
    private func waitUntil(
        timeout: Duration = .seconds(1),
        _ condition: @escaping @MainActor () -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while !condition(), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(condition())
    }
}
