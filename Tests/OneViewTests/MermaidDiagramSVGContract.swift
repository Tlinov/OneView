import AppKit
import Foundation
@testable import OneView
import Testing
import WebKit

enum MermaidDiagramSVGContract {
    @MainActor
    static func proveIsolationAndReuse(
        webView: WKWebView,
        state: MermaidIntegrationState
    ) async throws {
        let repeatedIDs = Set(state.diagrams[0].ids).intersection(state.diagrams[2].ids)
        #expect(!repeatedIDs.isEmpty)
        #expect(state.diagrams[0].hasShadowRoot && state.diagrams[2].hasShadowRoot)

        let first = try await screenSVG(webView, blockIndex: 0)
        let official = try await screenSVG(webView, blockIndex: 1)
        let repeated = try await screenSVG(webView, blockIndex: 2)
        #expect(first == repeated)
        #expect(!containsExternalResource(first))
        #expect(!containsExternalResource(official))

        let leakedIDs = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            "String(document.querySelectorAll('article svg[id], article svg [id]').length)"
        )
        #expect(leakedIDs == "0")
        try await expectCopyAndExport(webView: webView, blockIndex: 0, screenSVG: first)
        try await expectCopyAndExport(webView: webView, blockIndex: 1, screenSVG: official)
    }

    @MainActor
    static func screenSVG(_ webView: WKWebView, blockIndex: Int) async throws -> String {
        try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            "window.OneViewDocumentBridge.svgForBlock(\(blockIndex)) || ''"
        )
    }

    static func containsExternalResource(_ svg: String) -> Bool {
        let normalized = svg.lowercased()
        return normalized.contains("@import") ||
            normalized.contains("url(http") ||
            normalized.contains("href=\"http") ||
            normalized.contains("href='http") ||
            normalized.contains("src=\"http") ||
            normalized.contains("src='http")
    }

    @MainActor
    private static func expectCopyAndExport(
        webView: WKWebView,
        blockIndex: Int,
        screenSVG: String
    ) async throws {
        let actions = DiagramSVGActionController()
        let pasteboard = NSPasteboard(name: .init("oneview-diagram-\(UUID().uuidString)"))
        let copiedSVG = try await actions.copySVG(from: webView, blockIndex: blockIndex, to: pasteboard)
        #expect(copiedSVG == screenSVG)
        #expect(!containsExternalResource(copiedSVG))
        #expect(pasteboard.string(forType: .string) == screenSVG)

        let exportURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-diagram-\(UUID().uuidString).svg")
        defer { try? FileManager.default.removeItem(at: exportURL) }
        let exportedSVG = try await actions.exportSVG(from: webView, blockIndex: blockIndex, to: exportURL)
        #expect(exportedSVG == screenSVG)
        #expect(!containsExternalResource(exportedSVG))
        #expect(try String(contentsOf: exportURL, encoding: .utf8) == screenSVG)
    }
}
