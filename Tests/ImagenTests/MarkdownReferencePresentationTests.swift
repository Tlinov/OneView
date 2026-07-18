import AppKit
import Foundation
@testable import Imagen
import Testing
import WebKit

@Suite(.serialized)
struct MarkdownReferencePresentationTests {
    private let longURL = "https://myaccount.google.com/google-account-email?pli=1&rapt=opaque-token"
    private let compactLabel = "myaccount.google.com › google-account-email"
    private let longPath = "/Users/amir/Documents/projects/Imagen/Sources/Imagen/Resources/"
        + "DocumentRenderer/markdown-document-bridge.min.js"
    private let compactPath = "DocumentRenderer › markdown-document-bridge.min.js"

    @MainActor
    @Test("Long links show a compact destination without changing Markdown source")
    func longLinksUseCompactDestinationLabels() async throws {
        let source = "Bare \(longURL) and <\(longURL)>; explicit [Google account](\(longURL)). Path \(longPath)."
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
        #expect(try await renderedPaths(in: webView) == [compactPath])

        let editing = try await editingSnapshot(in: webView)
        #expect(editing.source == source)
        #expect(editing.compactReferences == [compactLabel, compactLabel, compactPath])
        #expect(!editing.visibleText.contains("rapt="))
        #expect(editing.visibleText.contains("Google account"))

        let revealed = try await revealFirstCompactLink(in: webView)
        #expect(revealed.visibleText.contains("rapt=opaque-token"))
        #expect(revealed.compactReferenceCount == 2)
        let firstLinkRange = try #require(source.range(of: longURL))
        let firstLinkStart = source.distance(from: source.startIndex, to: firstLinkRange.lowerBound)
        #expect((firstLinkStart ... firstLinkStart + longURL.count).contains(revealed.selectionStart))
    }

    @MainActor
    @Test("A URL used as its own Markdown label never disappears when editing begins")
    func authoredURLLabelStaysVisible() async throws {
        let source = "[\(longURL)](\(longURL))"
        let document = EditableTextDocument(
            url: FileManager.default.temporaryDirectory
                .appendingPathComponent("imagen-authored-url-label-\(UUID().uuidString).md"),
            format: .markdown,
            source: source
        )
        let (window, webView) = try await MermaidDiagramIntegrationHarness.hostedWindow(for: document)
        defer { window.orderOut(nil) }
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "Markdown link authored as a URL"
        ) { $0.source == source }

        #expect(try await renderedLinks(in: webView).map(\.text) == [compactLabel])
        let editing = try await activateRenderedReference("#document a", in: webView)
        #expect(editing.source == source)
        #expect(!editing.visibleText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        #expect(editing.visibleText.contains("myaccount.google.com"))
    }

    @MainActor
    @Test("A compact document path reveals its intact source for editing")
    func documentPathStaysEditable() async throws {
        let document = EditableTextDocument(
            url: FileManager.default.temporaryDirectory
                .appendingPathComponent("imagen-compact-path-\(UUID().uuidString).md"),
            format: .markdown,
            source: longPath
        )
        let (window, webView) = try await MermaidDiagramIntegrationHarness.hostedWindow(for: document)
        defer { window.orderOut(nil) }
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "Markdown document path"
        ) { $0.source == longPath }

        #expect(try await renderedPaths(in: webView) == [compactPath])
        let editing = try await activateRenderedReference(".imagen-compact-reference", in: webView)
        #expect(editing.source == longPath)
        #expect(!editing.visibleText.isEmpty)
        #expect(editing.visibleText.contains("markdown-document-bridge.min.js"))
    }

    @MainActor
    private func renderedLinks(in webView: WKWebView) async throws -> [RenderedLink] {
        let json = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            """
            JSON.stringify([...document.querySelectorAll('#document a:not(.imagen-compact-reference)')].map(link => ({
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
    private func renderedPaths(in webView: WKWebView) async throws -> [String] {
        let json = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            "JSON.stringify([...document.querySelectorAll('.imagen-compact-reference')].map(node => node.textContent))"
        )
        return try #require(
            try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String]
        )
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
                compactReferences: [...editor.querySelectorAll('.imagen-live-reference-compact')]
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
    private func activateRenderedReference(
        _ selector: String,
        in webView: WKWebView
    ) async throws -> EditingReferenceSnapshot {
        let json = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            """
            JSON.stringify((() => {
              const reference = document.querySelector('\(selector)');
              const bounds = reference.getBoundingClientRect();
              reference.dispatchEvent(new PointerEvent('pointerdown', {
                bubbles: true,
                metaKey: true,
                clientX: bounds.left + bounds.width / 2,
                clientY: bounds.top + bounds.height / 2
              }));
              const editor = document.querySelector('.imagen-block-editor');
              return { source: editor.value, visibleText: editor.querySelector('.cm-line').textContent };
            })())
            """
        )
        let object = try #require(
            try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: String]
        )
        return try EditingReferenceSnapshot(object)
    }

    @MainActor
    private func revealFirstCompactLink(in webView: WKWebView) async throws -> RevealedLinkSnapshot {
        let json = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            """
            JSON.stringify((() => {
              const compact = document.querySelector('.imagen-live-reference-compact');
              const bounds = compact.getBoundingClientRect();
              compact.dispatchEvent(new PointerEvent('pointerdown', {
                bubbles: true,
                metaKey: true,
                clientX: bounds.left + bounds.width * 0.7,
                clientY: bounds.top + bounds.height / 2
              }));
              const editor = document.querySelector('.imagen-block-editor');
              return {
                visibleText: editor.querySelector('.cm-line').textContent,
                compactReferenceCount: editor.querySelectorAll('.imagen-live-reference-compact').length,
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
    let compactReferences: [String]

    init(_ object: [String: Any]) throws {
        source = try #require(object["source"] as? String)
        visibleText = try #require(object["visibleText"] as? String)
        compactReferences = try #require(object["compactReferences"] as? [String])
    }
}

private struct EditingReferenceSnapshot {
    let source: String
    let visibleText: String

    init(_ object: [String: String]) throws {
        source = try #require(object["source"])
        visibleText = try #require(object["visibleText"])
    }
}

private struct RevealedLinkSnapshot {
    let visibleText: String
    let compactReferenceCount: Int
    let selectionStart: Int

    init(_ object: [String: Any]) throws {
        visibleText = try #require(object["visibleText"] as? String)
        compactReferenceCount = try #require(object["compactReferenceCount"] as? Int)
        selectionStart = try #require(object["selectionStart"] as? Int)
    }
}
