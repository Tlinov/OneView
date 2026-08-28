import AppKit
import CoreGraphics
import Foundation
@testable import OneView
@testable import OneViewApplication
import Testing
@preconcurrency import WebKit

struct TextDocumentTests {
    @Test func detectsStableTextSyntaxProfiles() {
        #expect(TextDocumentFormat.detect(URL(fileURLWithPath: "/tmp/readme.md")) == .markdown)
        #expect(TextDocumentFormat.detect(URL(fileURLWithPath: "/tmp/flow.mmd")) == .mermaid)
        #expect(TextDocumentFormat.detect(URL(fileURLWithPath: "/tmp/data.json")) == .source(.json))
        #expect(
            MediaFormatPolicy.kind(for: URL(fileURLWithPath: "/tmp/source.ts"))
                == .text(.source(.typescript))
        )
        #expect(TextDocumentFormat.detect(URL(fileURLWithPath: "/tmp/output.log")) == .source(.log))
        #expect(TextDocumentSyntax.plain.wrapsLines)
        #expect(TextDocumentSyntax.log.wrapsLines)
        #expect(!TextDocumentSyntax.json.wrapsLines)
        #expect(!TextDocumentSyntax.csv.wrapsLines)
    }

    @MainActor
    @Test func mermaidKeepsItsExactSourceWithoutAMarkdownEnvelope() {
        let source = "graph TD\nA[```] --> B"
        let document = EditableTextDocument(
            url: URL(fileURLWithPath: "/tmp/flow.mmd"),
            format: .mermaid,
            source: source
        )

        #expect(document.source == source)
        #expect(document.format.presentationProfile == .mermaid)
        #expect(document.replaceSource("graph LR\nStart --> Done"))
        #expect(document.source == "graph LR\nStart --> Done")
    }

    @Test func documentShellLoadsOneExternalRuntimeWithoutDocumentPayload() throws {
        let html = try TextDocumentHTML.shell()

        #expect(html.contains("text-document-runtime.min.js"))
        #expect(html.contains("mermaid-diagram-renderer.min.js"))
        #expect(html.contains("connect-src 'none'"))
        #expect(html.contains("id=\"document-editor\""))
        #expect(html.contains("html,body,#document-editor { background:transparent; }"))
        #expect(!html.contains("linear-gradient"))
        #expect(!html.contains("radial-gradient"))
        #expect(html.utf8.count < 20000)
        #expect(!html.contains("markdown-document-bridge"))
        #expect(!html.contains("markdown-live-editor"))
        #expect(!html.contains("mermaid.run"))
    }

    @MainActor
    @Test func textWebSurfaceRevealsItsHostWindowMaterial() {
        let surface = TextDocumentPresentationSurface()

        #expect(!surface.renderingView.isOpaque)
        #expect(surface.renderingView.revealsHostWindowMaterial)
    }

    @MainActor
    @Test func textWebSurfaceProducesTransparentPixelsInLightAndDarkAppearances() async throws {
        for appearanceName in [NSAppearance.Name.aqua, .darkAqua] {
            let surface = TextDocumentPresentationSurface()
            surface.canvasView.frame = CGRect(x: 0, y: 0, width: 120, height: 80)
            surface.canvasView.appearance = NSAppearance(named: appearanceName)
            surface.canvasView.layoutSubtreeIfNeeded()
            defer { surface.invalidate() }

            surface.renderingView.loadHTMLString(
                "<!doctype html><style>html,body{margin:0;width:100%;height:100%;background:transparent}</style>",
                baseURL: nil
            )
            try await waitForTransparentDocument(in: surface)
            let configuration = WKSnapshotConfiguration()
            configuration.rect = surface.renderingView.bounds
            let image = try await surface.frameProbe.snapshot(
                of: surface.renderingView,
                configuration: configuration,
                timeout: .seconds(2)
            )

            #expect(try alpha(of: image) == 0, "Appearance: \(appearanceName.rawValue)")
        }
    }

    @MainActor
    @Test func editsAndAtomicallySavesTheSourceDocument() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-text-\(UUID().uuidString).md")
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
    @Test func viewerOpensMarkdownThroughTheTextDocumentOwner() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-viewer-\(UUID().uuidString).md")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("# Document".utf8).write(to: url)

        let viewer = ViewerModel()
        viewer.open(url)
        try await waitUntil {
            if case .presented(_, .text) = viewer.state { return true }
            return false
        }

        guard case let .presented(asset, .text(presentation)) = viewer.state,
              let document = presentation.document
        else {
            Issue.record("Viewer did not open Markdown as an editable text document")
            return
        }
        #expect(asset.url == url)
        #expect(document.source == "# Document")
    }

    @MainActor
    private func waitUntil(
        timeout: Duration = .seconds(5),
        _ condition: @escaping @MainActor () -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while !condition(), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(condition())
    }

    @MainActor
    private func waitForTransparentDocument(
        in surface: TextDocumentPresentationSurface
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(2))
        while clock.now < deadline {
            let state = try? await surface.frameProbe.evaluateJavaScript(
                "document.readyState",
                in: surface.renderingView,
                timeout: .milliseconds(200)
            ) as? String
            if state == "complete" { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw PresentationPreparationError.timedOut
    }

    private func alpha(of image: NSImage) throws -> UInt8 {
        let source = try #require(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = try #require(CGContext(
            data: &pixel,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(source, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return pixel[3]
    }
}
