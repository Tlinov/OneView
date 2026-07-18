import AppKit
import Foundation
@testable import Imagen
import Testing
import WebKit

@Suite(.serialized)
struct MarkdownSourceFidelityIntegrationTests {
    @MainActor
    @Test("A local edit preserves CRLF, reference definitions, tables, and inline HTML byte-for-byte")
    func sourceBackedEditingChangesOnlyTheSelectedSpan() async throws {
        let source = [
            "Intro [ref].",
            "",
            "| A | B |",
            "| --- | --- |",
            "| one | two |",
            "",
            "<span data-kind=\"kept\">raw</span>",
            "",
            "[ref]: https://example.com \"Title\"",
            "",
        ].joined(separator: "\r\n")
        let punctuated = source.replacingOccurrences(of: "Intro", with: "Intro!", options: .anchored)
        let lineBroken = source.replacingOccurrences(
            of: "Intro [ref].",
            with: "Intro! [ref].\r\n",
            options: .anchored
        )
        let expected = source.replacingOccurrences(
            of: "Intro [ref].",
            with: "Intro! [ref].\r\nNext",
            options: .anchored
        )
        let document = sourceDocument(source)
        let (window, webView) = try await MermaidDiagramIntegrationHarness.hostedWindow(for: document)
        defer { window.orderOut(nil) }
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "source-fidelity document"
        ) { $0.source == source }
        _ = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            "window.ImagenDocumentBridge.beginEditing(0, 5); 'editing'"
        )
        let inputClient = try #require(window.firstResponder as? NSTextInputClient)
        inputClient.insertText("!", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await waitUntil { document.source == punctuated }
        _ = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            "window.ImagenDocumentBridge.beginEditing(0, 13); 'end-of-line'"
        )
        let insertNewline = try keyEvent("\r", keyCode: 36, in: webView)
        #expect(webView.performKeyEquivalent(with: insertNewline))
        try await waitUntil { document.source == lineBroken }
        inputClient.insertText("Next", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await waitUntil { document.source == expected }
        #expect(Data(document.source.utf8) == Data(expected.utf8))
        try await verifyCommittedDocument(document, source: expected, in: webView)
    }
}

private extension MarkdownSourceFidelityIntegrationTests {
    @MainActor
    func sourceDocument(_ source: String) -> EditableTextDocument {
        EditableTextDocument(
            url: FileManager.default.temporaryDirectory
                .appendingPathComponent("imagen-source-fidelity-\(UUID().uuidString).md"),
            format: .markdown,
            source: source
        )
    }

    @MainActor
    func verifyCommittedDocument(
        _ document: EditableTextDocument,
        source: String,
        in webView: WKWebView
    ) async throws {
        _ = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            "window.ImagenDocumentBridge.finishEditing(); 'finishing'"
        )
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "byte-identical edited document"
        ) { $0.source == source && !$0.pending }

        let rawModes = try await rawBlockSnapshots(in: webView)
        #expect(rawModes["table"]?.contains("| --- | --- |") == true)
        #expect(rawModes["html"] == "<span data-kind=\"kept\">raw</span>")
        #expect(document.source.contains("[ref]: https://example.com \"Title\"\r\n"))
    }

    @MainActor
    func keyEvent(_ characters: String, keyCode: UInt16, in webView: WKWebView) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: webView.window?.windowNumber ?? 0,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: keyCode
        ))
    }

    @MainActor
    func rawBlockSnapshots(in webView: WKWebView) async throws -> [String: String] {
        var snapshots: [String: String] = [:]
        for type in ["table", "html"] {
            let blockIndex = try await MermaidDiagramIntegrationHarness.evaluate(
                webView,
                """
                String([...document.querySelectorAll('.imagen-block')]
                  .find(candidate => candidate.dataset.blockType === '\(type)')
                  ?.dataset.blockIndex ?? -1)
                """
            )
            #expect(blockIndex != "-1")
            _ = try await MermaidDiagramIntegrationHarness.evaluate(
                webView,
                "window.ImagenDocumentBridge.beginEditing(\(blockIndex), 0); 'editing'"
            )
            snapshots[type] = try await MermaidDiagramIntegrationHarness.evaluate(
                webView,
                "document.querySelector('.imagen-block-editor')?.value || ''"
            )
            _ = try await MermaidDiagramIntegrationHarness.evaluate(
                webView,
                "window.ImagenDocumentBridge.finishEditing(); 'finishing'"
            )
            try await waitForEditorIdle(in: webView)
        }
        return snapshots
    }

    @MainActor
    func waitForEditorIdle(in webView: WKWebView, timeout: Duration = .seconds(2)) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        var status = ""
        while clock.now < deadline {
            status = try await MermaidDiagramIntegrationHarness.evaluate(
                webView,
                "window.ImagenDocumentBridge.inspect().editor.status"
            )
            if status == "idle" { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("Timed out waiting for the Markdown editor to finish; last status: \(status)")
    }

    @MainActor
    func waitUntil(
        timeout: Duration = .seconds(1),
        _ condition: @escaping @MainActor () -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while !condition(), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(condition())
    }
}
