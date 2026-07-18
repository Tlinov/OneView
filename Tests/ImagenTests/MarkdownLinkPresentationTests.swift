import AppKit
import Foundation
@testable import Imagen
import Testing
import WebKit

@Suite(.serialized)
struct MarkdownLinkPresentationTests {
    private let longURL = "https://myaccount.google.com/google-account-email?pli=1&rapt=opaque-token"
    private let compactLabel = "myaccount.google.com › google-account-email"

    @MainActor
    @Test("Long links show a compact destination without changing Markdown source")
    func longLinksUseCompactDestinationLabels() async throws {
        let source = "Bare \(longURL) and <\(longURL)>; explicit [Google account](\(longURL))."
        let document = EditableTextDocument(
            url: FileManager.default.temporaryDirectory
                .appendingPathComponent("imagen-compact-links-\(UUID().uuidString).md"),
            format: .markdown,
            source: source
        )
        let (window, webView) = try await MermaidDiagramIntegrationHarness.hostedWindow(for: document)
        defer { window.orderOut(nil) }
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "Markdown with compact links"
        ) { $0.source == source }

        let rendered = try await renderedLinks(in: webView)
        #expect(rendered.map(\.text) == [compactLabel, compactLabel, "Google account"])
        #expect(rendered.allSatisfy { $0.href == longURL })
        #expect(rendered.map(\.title) == [longURL, longURL, ""])

        let editing = try await editingSnapshot(in: webView)
        #expect(editing.source == source)
        #expect(editing.compactLinks == [compactLabel, compactLabel])
        #expect(!editing.visibleText.contains("rapt="))
        #expect(editing.visibleText.contains("Google account"))

        let revealed = try await revealFirstCompactLink(in: webView)
        #expect(revealed.visibleText.contains("rapt=opaque-token"))
        #expect(revealed.compactLinkCount == 1)
        let firstLinkRange = try #require(source.range(of: longURL))
        let firstLinkStart = source.distance(from: source.startIndex, to: firstLinkRange.lowerBound)
        #expect((firstLinkStart ... firstLinkStart + longURL.count).contains(revealed.selectionStart))
    }

    @MainActor
    private func renderedLinks(in webView: WKWebView) async throws -> [RenderedLink] {
        let json = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            """
            JSON.stringify([...document.querySelectorAll('#document a')].map(link => ({
              text: link.textContent,
              href: link.href,
              title: link.title
            })))
            """
        )
        let objects = try #require(
            try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: String]]
        )
        return try objects.map(RenderedLink.init)
    }

    @MainActor
    private func editingSnapshot(in webView: WKWebView) async throws -> EditingLinkSnapshot {
        let json = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            """
            JSON.stringify((() => {
              window.ImagenDocumentBridge.beginEditing(0, 0);
              const editor = document.querySelector('.imagen-block-editor');
              return {
                source: editor.value,
                visibleText: editor.querySelector('.cm-line').textContent,
                compactLinks: [...editor.querySelectorAll('.imagen-live-link-compact')]
                  .map(link => link.textContent)
              };
            })())
            """
        )
        let object = try #require(
            try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
        )
        return try EditingLinkSnapshot(object)
    }

    @MainActor
    private func revealFirstCompactLink(in webView: WKWebView) async throws -> RevealedLinkSnapshot {
        let json = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            """
            JSON.stringify((() => {
              const compact = document.querySelector('.imagen-live-link-compact');
              const bounds = compact.getBoundingClientRect();
              compact.dispatchEvent(new PointerEvent('pointerdown', {
                bubbles: true,
                clientX: bounds.left + bounds.width * 0.7,
                clientY: bounds.top + bounds.height / 2
              }));
              const editor = document.querySelector('.imagen-block-editor');
              return {
                visibleText: editor.querySelector('.cm-line').textContent,
                compactLinkCount: editor.querySelectorAll('.imagen-live-link-compact').length,
                selectionStart: editor.selectionStart
              };
            })())
            """
        )
        let object = try #require(
            try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
        )
        return try RevealedLinkSnapshot(object)
    }
}

private struct RenderedLink {
    let text: String
    let href: String
    let title: String

    init(_ object: [String: String]) throws {
        text = try #require(object["text"])
        href = try #require(object["href"])
        title = try #require(object["title"])
    }
}

private struct EditingLinkSnapshot {
    let source: String
    let visibleText: String
    let compactLinks: [String]

    init(_ object: [String: Any]) throws {
        source = try #require(object["source"] as? String)
        visibleText = try #require(object["visibleText"] as? String)
        compactLinks = try #require(object["compactLinks"] as? [String])
    }
}

private struct RevealedLinkSnapshot {
    let visibleText: String
    let compactLinkCount: Int
    let selectionStart: Int

    init(_ object: [String: Any]) throws {
        visibleText = try #require(object["visibleText"] as? String)
        compactLinkCount = try #require(object["compactLinkCount"] as? Int)
        selectionStart = try #require(object["selectionStart"] as? Int)
    }
}
