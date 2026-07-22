import AppKit
import Foundation
@testable import Imagen
import SwiftUI
import Testing
import WebKit

struct TextDocumentWindowZoomIntegrationTests {
    @MainActor
    @Test func markdownZoomExpandsTheWindowBeforeBecomingViewportDetail() async throws {
        let fixture = makeFixture(format: .markdown, source: "# Document\n\nReadable text")
        defer { fixture.window.orderOut(nil) }
        let webView = try await waitForSubview(NavigationAwareMarkdownWebView.self, in: fixture.window)
        let fittedFrame = fixture.window.frame

        fixture.controls.perform(.zoomIn)
        try await waitUntil("Markdown window and text magnification") {
            fixture.window.frame.width > fittedFrame.width && webView.magnification > 1
        }

        #expect(abs(webView.magnification - 1.25) < 0.001)
        #expect(fixture.window.frame.width > fittedFrame.width)
    }

    @MainActor
    @Test func plainTextZoomExpandsTheWindowAndItsEditableType() async throws {
        let fixture = makeFixture(format: .plainText(language: nil), source: "Editable text")
        defer { fixture.window.orderOut(nil) }
        let textView = try await waitForSubview(NSTextView.self, in: fixture.window)
        let fittedFrame = fixture.window.frame
        let fittedFontSize = try #require(textView.font?.pointSize)

        fixture.controls.perform(.zoomIn)
        try await waitUntil("plain-text window and font magnification") {
            fixture.window.frame.width > fittedFrame.width
                && (textView.font?.pointSize ?? 0) > fittedFontSize
        }

        #expect(abs((textView.font?.pointSize ?? 0) - fittedFontSize * 1.25) < 0.001)
        #expect(textView.isEditable)
    }

    @MainActor
    @Test func repeatedMarkdownZoomPreservesTheA4ViewportShapeAtTheDisplayEdge() async throws {
        let fixture = makeFixture(
            format: .markdown,
            source: "# Relational Balance Transformation\n\nReadable document structure"
        )
        defer { fixture.window.orderOut(nil) }
        let webView = try await waitForSubview(NavigationAwareMarkdownWebView.self, in: fixture.window)
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "A4 zoom document"
        ) { $0.commitCount >= 1 }
        let fittedContent = fixture.window.contentRect(forFrameRect: fixture.window.frame).size

        var previousMagnification = webView.magnification
        for step in 0 ..< 6 {
            let expectedMinimum = previousMagnification + 0.001
            fixture.controls.perform(.zoomIn)
            try await waitUntil("text zoom step \(step + 1)") {
                webView.magnification > expectedMinimum
            }
            previousMagnification = webView.magnification
        }

        let zoomedContent = fixture.window.contentRect(forFrameRect: fixture.window.frame).size
        #expect(webView.magnification > 2)
        #expect(abs(zoomedContent.width / zoomedContent.height
                - fittedContent.width / fittedContent.height) < 0.001)
        #expect(fixture.window.frame.height == 1400)
        #expect(fixture.window.frame.width < 1800)
    }

    @MainActor
    private func makeFixture(format: TextDocumentFormat, source: String) -> TextZoomFixture {
        let document = EditableTextDocument(
            url: FileManager.default.temporaryDirectory
                .appendingPathComponent("imagen-text-window-zoom-\(UUID().uuidString).txt"),
            format: format,
            source: source
        )
        let controls = ViewerControls()
        let window = NSWindow(
            contentRect: CGRect(x: 200, y: 150, width: 640, height: 720),
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        let display = ViewerDisplayContext(
            visibleFrame: CGRect(x: 0, y: 25, width: 1800, height: 1400),
            backingScale: 2
        )
        let sizer = ViewerWindowSizer()
        window.contentViewController = NSHostingController(rootView: TextZoomHarness(
            document: document,
            controls: controls,
            resizeWindow: { factor in
                sizer.zoom(window: window, factor: factor, display: display)
            }
        ))
        sizer.fitTextDocument(window: window, assetID: document.url, display: display)
        window.orderFrontRegardless()
        return TextZoomFixture(window: window, controls: controls)
    }

    @MainActor
    private func waitForSubview<View: NSView>(
        _ type: View.Type,
        in window: NSWindow
    ) async throws -> View {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(3))
        while clock.now < deadline {
            window.contentView?.layoutSubtreeIfNeeded()
            if let view = window.contentView.flatMap({ findSubview(type, in: $0) }) {
                return view
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        return try #require(window.contentView.flatMap { findSubview(type, in: $0) })
    }

    @MainActor
    private func findSubview<View: NSView>(_ type: View.Type, in root: NSView) -> View? {
        if let view = root as? View { return view }
        return root.subviews.lazy.compactMap { findSubview(type, in: $0) }.first
    }

    @MainActor
    private func waitUntil(
        _ description: String,
        condition: @escaping @MainActor () -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(3))
        while !condition(), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        if !condition() { Issue.record("Timed out waiting for \(description)") }
    }
}

struct TextDocumentZoomControllerTests {
    @Test func detailZoomReturnsToTheWindowBoundaryBeforeShrinkingTheWindow() throws {
        let controller = TextDocumentZoomController()
        var windowScale: CGFloat = 1
        var windowCalls = 0
        let resizeWindow: (CGFloat) -> ViewerWindowZoomTransition? = { factor in
            windowCalls += 1
            guard windowScale < 1.25 || factor < 1 else { return nil }
            let previous = windowScale
            windowScale *= factor
            return ViewerWindowZoomTransition(
                contentSize: CGSize(width: 700, height: 900),
                scaleFactor: windowScale / previous
            )
        }

        let coupled = controller.targetMagnification(
            factor: 1.25,
            currentMagnification: 1,
            resizeWindow: resizeWindow
        )
        let detailed = try controller.targetMagnification(
            factor: 1.25,
            currentMagnification: #require(coupled),
            resizeWindow: resizeWindow
        )
        let returnedToBoundary = try controller.targetMagnification(
            factor: 0.8,
            currentMagnification: #require(detailed),
            resizeWindow: resizeWindow
        )

        #expect(coupled == 1.25)
        #expect(detailed == 1.5625)
        #expect(returnedToBoundary == coupled)
        #expect(windowCalls == 2)

        let shrunken = try controller.targetMagnification(
            factor: 0.8,
            currentMagnification: #require(returnedToBoundary),
            resizeWindow: resizeWindow
        )
        #expect(abs((shrunken ?? 0) - 1) < 0.001)
        #expect(windowCalls == 3)
    }
}

@MainActor
private struct TextZoomFixture {
    let window: NSWindow
    let controls: ViewerControls
}

private struct TextZoomHarness: View {
    @ObservedObject var document: EditableTextDocument
    @ObservedObject var controls: ViewerControls
    let resizeWindow: (CGFloat) -> ViewerWindowZoomTransition?

    var body: some View {
        TextDocumentCanvas(
            document: document,
            command: controls.command,
            resizeWindow: resizeWindow
        )
    }
}
