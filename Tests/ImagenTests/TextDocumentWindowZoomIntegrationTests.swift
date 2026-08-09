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
        let webView = try await waitForSubview(TextDocumentWebView.self, in: fixture.window)
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "command-zoom document"
        ) { $0.commitCount >= 1 }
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
        let fixture = makeFixture(format: .source(.plain), source: "Editable text")
        defer { fixture.window.orderOut(nil) }
        let webView = try await waitForSubview(TextDocumentWebView.self, in: fixture.window)
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "plain-text CodeMirror"
        ) { $0.commitCount >= 1 }
        let fittedFrame = fixture.window.frame
        let before = try await editorGeometry(in: webView)

        fixture.controls.perform(.zoomIn)
        try await waitUntil("plain-text window and viewport magnification") {
            fixture.window.frame.width > fittedFrame.width
                && webView.magnification > 1
        }

        let after = try await editorGeometry(in: webView)
        #expect(abs(webView.magnification - 1.25) < 0.001)
        #expect(before == after)
        #expect(try await editorIsEditable(in: webView))
    }

    @MainActor
    @Test func plainTextZoomKeepsItsLayoutAndReturnsExactlyFromDetail() async throws {
        let fixture = makeFixture(
            format: .source(.plain),
            source: String(repeating: "A stable logical line with enough text to expose reflow. ", count: 12)
        )
        defer { fixture.window.orderOut(nil) }
        let webView = try await waitForSubview(TextDocumentWebView.self, in: fixture.window)
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "stable plain-text layout"
        ) { $0.commitCount >= 1 }
        let fittedFrame = fixture.window.frame
        let geometry = try await editorGeometry(in: webView)

        for _ in 0 ..< 6 {
            let previous = webView.magnification
            fixture.controls.perform(.zoomIn)
            try await waitUntil("plain-text detail zoom in") {
                webView.magnification > previous + 0.001
            }
        }
        #expect(webView.magnification > 3)
        #expect(fixture.window.frame.height == 1400)
        #expect(try await (editorGeometry(in: webView)).isApproximatelyEqual(to: geometry))

        for _ in 0 ..< 6 {
            let previous = webView.magnification
            fixture.controls.perform(.zoomOut)
            try await waitUntil("plain-text detail zoom out") {
                webView.magnification < previous - 0.001
            }
        }
        #expect(abs(webView.magnification - 1) < 0.000_001)
        #expect(fixture.window.frame == fittedFrame)
        #expect(try await (editorGeometry(in: webView)).isApproximatelyEqual(to: geometry))
    }

    @MainActor
    @Test func repeatedMarkdownZoomPreservesTheA4ViewportShapeAtTheDisplayEdge() async throws {
        let fixture = makeFixture(
            format: .markdown,
            source: "# Relational Balance Transformation\n\nReadable document structure"
        )
        defer { fixture.window.orderOut(nil) }
        let webView = try await waitForSubview(TextDocumentWebView.self, in: fixture.window)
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
    @Test func markdownKeepsOneLogicalLayoutAcrossWindowAndDetailZoom() async throws {
        let fixture = makeFixture(
            format: .markdown,
            source: """
            # Relational Balance Transformer

            > A long paragraph that used to reflow while the window and WebKit magnification grew \
            together. This sentence deliberately crosses the old wrapping threshold.

            ## Next section

            Readable text.
            """
        )
        defer { fixture.window.orderOut(nil) }
        let webView = try await waitForSubview(TextDocumentWebView.self, in: fixture.window)
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "stable-layout zoom document"
        ) { $0.commitCount >= 1 }
        let before = try await layoutMetrics(in: webView)

        for _ in 0 ..< 30 {
            webView.zoomDocument(by: 1.02, viewportAnchor: CGPoint(x: 0.31, y: 0.42))
        }
        let after = try await layoutMetrics(in: webView)

        #expect(webView.magnification > 1.7)
        #expect(fixture.window.frame.height == 1400)
        #expect(abs(after.articleWidth - before.articleWidth) < 0.01)
        #expect(abs(after.headingWidth - before.headingWidth) < 0.01)
        #expect(abs(after.quoteY - before.quoteY) < 0.01)
    }

    @MainActor
    @Test func markdownZoomRoundTripIsExactAcrossTheWindowDetailBoundary() async throws {
        let fixture = makeFixture(
            format: .markdown,
            source: "# Reversible viewport\n\n> Stable content.\n\n## Section\n\nText."
        )
        defer { fixture.window.orderOut(nil) }
        let webView = try await waitForSubview(TextDocumentWebView.self, in: fixture.window)
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "reversible zoom document"
        ) { $0.commitCount >= 1 }
        let fittedFrame = fixture.window.frame
        let before = try await layoutMetrics(in: webView)
        let step: CGFloat = 1.02

        for _ in 0 ..< 30 {
            webView.zoomDocument(by: step)
        }
        for _ in 0 ..< 30 {
            webView.zoomDocument(by: 1 / step)
        }
        let after = try await layoutMetrics(in: webView)

        #expect(abs(webView.magnification - 1) < 0.000_001)
        #expect(abs(fixture.window.frame.minX - fittedFrame.minX) < 0.01)
        #expect(abs(fixture.window.frame.minY - fittedFrame.minY) < 0.01)
        #expect(abs(fixture.window.frame.width - fittedFrame.width) < 0.01)
        #expect(abs(fixture.window.frame.height - fittedFrame.height) < 0.01)
        #expect(after == before)
    }

    @MainActor
    @Test func subpixelZoomStepsDoNotInventWindowAnchorsOrDrift() async throws {
        let fixture = makeFixture(format: .markdown, source: "# Subpixel steps\n\nStable text.")
        defer { fixture.window.orderOut(nil) }
        let webView = try await waitForSubview(TextDocumentWebView.self, in: fixture.window)
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "subpixel zoom document"
        ) { $0.commitCount >= 1 }
        let fittedFrame = fixture.window.frame
        let step: CGFloat = 1.0005

        for _ in 0 ..< 10 {
            webView.zoomDocument(by: step)
        }
        for _ in 0 ..< 10 {
            webView.zoomDocument(by: 1 / step)
        }

        #expect(abs(webView.magnification - 1) < 0.000_001)
        #expect(fixture.window.frame == fittedFrame)
    }

    @MainActor
    @Test func edgeAnchoredDetailZoomKeepsTheReadingColumnVisible() async throws {
        let fixture = makeFixture(
            format: .markdown,
            source: String(repeating: "Readable text remains on screen through detail zoom.\n\n", count: 120)
        )
        defer { fixture.window.orderOut(nil) }
        let webView = try await waitForSubview(TextDocumentWebView.self, in: fixture.window)
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "edge-anchored detail zoom document"
        ) { $0.commitCount >= 1 }

        for _ in 0 ..< 40 {
            webView.zoomDocument(by: 1.04, viewportAnchor: CGPoint(x: 0.05, y: 0.5))
        }
        fixture.window.contentView?.layoutSubtreeIfNeeded()
        let snapshot = try await webView.takeSnapshot(configuration: nil)
        #expect(visibleInkPixelCount(in: snapshot) > 100)
    }

    @MainActor
    @Test func fitCommandRestoresTextFromDetailZoom() async throws {
        let fixture = makeFixture(format: .markdown, source: "# Recoverable zoom\n\nReadable text.")
        defer { fixture.window.orderOut(nil) }
        let webView = try await waitForSubview(TextDocumentWebView.self, in: fixture.window)
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "recoverable zoom document"
        ) { $0.commitCount >= 1 }
        let fittedFrame = fixture.window.frame

        for _ in 0 ..< 8 {
            fixture.controls.perform(.zoomIn)
        }
        try await waitUntil("detail zoom") { webView.magnification > 1.001 }
        fixture.controls.perform(.fit)
        try await waitUntil("fitted text document") {
            abs(webView.magnification - 1) < 0.000_001 && fixture.window.frame == fittedFrame
        }

        #expect(abs(webView.magnification - 1) < 0.000_001)
        #expect(fixture.window.frame == fittedFrame)
    }

    @MainActor
    @Test func repeatedCommandZoomKeepsTheReadingColumnVisible() async throws {
        let fixture = makeFixture(
            format: .markdown,
            source: String(repeating: "Command zoom keeps this text visible.\n\n", count: 120)
        )
        defer { fixture.window.orderOut(nil) }
        let webView = try await waitForSubview(TextDocumentWebView.self, in: fixture.window)
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "repeated command zoom document"
        ) { $0.commitCount >= 1 }

        for step in 0 ..< 6 {
            let previous = webView.magnification
            fixture.controls.perform(.zoomIn)
            try await waitUntil("command zoom step \(step + 1)") {
                webView.magnification > previous + 0.001
            }
            try await Task.sleep(for: .milliseconds(80))
        }

        let snapshot = try await webView.takeSnapshot(configuration: nil)
        #expect(visibleInkPixelCount(in: snapshot) > 100)
    }
}

private extension TextDocumentWindowZoomIntegrationTests {
    @MainActor
    func makeFixture(format: TextDocumentFormat, source: String) -> TextZoomFixture {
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
        let hostingView = NSHostingView(rootView: TextZoomHarness(
            document: document,
            controls: controls,
            scaleWindow: { magnification in
                sizer.scaleTextDocument(
                    window: window,
                    magnification: magnification,
                    display: display
                )
            }
        ))
        hostingView.sizingOptions = []
        let container = NSView(frame: window.contentRect(forFrameRect: window.frame))
        hostingView.frame = container.bounds
        hostingView.autoresizingMask = [.width, .height]
        container.addSubview(hostingView)
        window.contentView = container
        sizer.fitTextDocument(
            window: window,
            assetID: document.url,
            display: display,
            force: true
        )
        return TextZoomFixture(window: window, controls: controls)
    }

    @MainActor
    func waitForSubview<View: NSView>(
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
    func findSubview<View: NSView>(_ type: View.Type, in root: NSView) -> View? {
        if let view = root as? View { return view }
        return root.subviews.lazy.compactMap { findSubview(type, in: $0) }.first
    }

    @MainActor
    func waitUntil(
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

    @MainActor
    func layoutMetrics(in webView: WKWebView) async throws -> MarkdownLayoutMetrics {
        let json = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            """
            JSON.stringify((() => {
              const article = document.querySelector('.cm-content').getBoundingClientRect();
              const heading = document.querySelector('.imagen-heading-1').getBoundingClientRect();
              const quote = document.querySelector('.imagen-blockquote').getBoundingClientRect();
              return { articleWidth: article.width, headingWidth: heading.width, quoteY: quote.y };
            })())
            """
        )
        let data = try #require(json.data(using: .utf8))
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Double])
        return try MarkdownLayoutMetrics(
            articleWidth: #require(object["articleWidth"]),
            headingWidth: #require(object["headingWidth"]),
            quoteY: #require(object["quoteY"])
        )
    }

    @MainActor
    func editorGeometry(in webView: WKWebView) async throws -> MarkdownLayoutMetrics {
        let json = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            """
            JSON.stringify((() => {
              const content = document.querySelector('.cm-content').getBoundingClientRect();
              const line = document.querySelector('.cm-line').getBoundingClientRect();
              return { articleWidth: content.width, headingWidth: line.width, quoteY: line.y };
            })())
            """
        )
        let data = try #require(json.data(using: .utf8))
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Double])
        return try MarkdownLayoutMetrics(
            articleWidth: #require(object["articleWidth"]),
            headingWidth: #require(object["headingWidth"]),
            quoteY: #require(object["quoteY"])
        )
    }

    @MainActor
    func editorIsEditable(in webView: WKWebView) async throws -> Bool {
        try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            "String(window.ImagenDocumentBridge.inspect().editor.editable)"
        ) == "true"
    }

    func visibleInkPixelCount(in image: NSImage) -> Int {
        guard let representation = image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)) else {
            return 0
        }
        var count = 0
        for pixelY in stride(from: 0, to: representation.pixelsHigh, by: 3) {
            for pixelX in stride(from: 0, to: representation.pixelsWide, by: 3) {
                guard let color = representation.colorAt(x: pixelX, y: pixelY)?
                    .usingColorSpace(.deviceRGB)
                else {
                    continue
                }
                if max(color.redComponent, color.greenComponent, color.blueComponent) > 0.55 {
                    count += 1
                }
            }
        }
        return count
    }
}

private struct MarkdownLayoutMetrics: Equatable {
    let articleWidth: Double
    let headingWidth: Double
    let quoteY: Double

    func isApproximatelyEqual(to other: Self, tolerance: Double = 0.01) -> Bool {
        abs(articleWidth - other.articleWidth) < tolerance
            && abs(headingWidth - other.headingWidth) < tolerance
            && abs(quoteY - other.quoteY) < tolerance
    }
}

struct TextZoomInputControllerTests {
    @MainActor
    @Test func newlyMountedViewportIgnoresTheCommandThatPredatesIt() throws {
        let controls = ViewerControls()
        controls.perform(.zoomIn)
        let command = try #require(controls.command)
        let controller = TextZoomInputController(lastCommandID: command.id)

        #expect(controller.command(for: command) == nil)
        controls.perform(.zoomOut)
        #expect(controller.command(for: controls.command) == .zoomOut)
    }

    @Test func magnificationGestureKeepsOneScreenAnchorUntilItEnds() throws {
        let controller = TextZoomInputController()
        let initialAnchor = CGPoint(x: 320, y: 480)
        let began = try #require(controller.step(
            phase: .began,
            magnification: 0.1,
            viewportAnchor: initialAnchor
        ))
        let changed = try #require(controller.step(
            phase: .changed,
            magnification: 0.1,
            viewportAnchor: CGPoint(x: 410, y: 570)
        ))

        #expect(began.viewportAnchor == initialAnchor)
        #expect(changed.viewportAnchor == initialAnchor)
        #expect(controller.step(
            phase: .ended,
            magnification: 0,
            viewportAnchor: CGPoint(x: 410, y: 570)
        ) == nil)

        let nextGesture = try #require(controller.step(
            phase: .changed,
            magnification: 0.1,
            viewportAnchor: CGPoint(x: 600, y: 700)
        ))
        #expect(nextGesture.viewportAnchor == CGPoint(x: 600, y: 700))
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
    let scaleWindow: TextDocumentWindowScaleHandler

    var body: some View {
        TextDocumentCanvas(
            document: document,
            command: controls.command,
            scaleWindow: scaleWindow
        )
        .ignoresSafeArea()
    }
}
