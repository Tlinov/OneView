import AppKit
import Darwin
import Foundation
@testable import OneView
@testable import OneViewApplication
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
        #expect(after.hasStableWidths(comparedTo: before))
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
        #expect(try await (editorGeometry(in: webView)).hasStableWidths(comparedTo: geometry))

        for _ in 0 ..< 6 {
            let previous = webView.magnification
            fixture.controls.perform(.zoomOut)
            try await waitUntil("plain-text detail zoom out") {
                webView.magnification < previous - 0.001
            }
        }
        try await waitForSettledViewport(
            in: webView,
            magnification: 1,
            description: "plain-text exact zoom return"
        )
        #expect(abs(webView.magnification - 1) < 0.000_001)
        #expect(fixture.window.frame == fittedFrame)
        let returnedGeometry = try await editorGeometry(in: webView)
        #expect(returnedGeometry.isApproximatelyEqual(to: geometry, tolerance: 0.5))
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
        let expectedMagnification = CGFloat(Darwin.pow(1.02, 30))
        try await waitForSettledViewport(
            in: webView,
            magnification: expectedMagnification,
            description: "coalesced detail zoom"
        )
        let after = try await layoutMetrics(in: webView)

        #expect(webView.magnification > 1.7)
        #expect(fixture.window.frame.height == 1400)
        #expect(abs(after.articleWidth - before.articleWidth) < 0.01)
        #expect(abs(after.headingWidth - before.headingWidth) < 0.01)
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
}

extension TextDocumentWindowZoomIntegrationTests {
    @MainActor
    func makeFixture(
        format: TextDocumentFormat,
        source: String,
        display: ViewerDisplayContext = ViewerDisplayContext(
            visibleFrame: CGRect(x: 0, y: 25, width: 1800, height: 1400),
            backingScale: 2
        )
    ) -> TextZoomFixture {
        let document = EditableTextDocument(
            url: FileManager.default.temporaryDirectory
                .appendingPathComponent("oneview-text-window-zoom-\(UUID().uuidString).txt"),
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
        let sizer = ViewerPresentationGeometryController()
        let windowScaler = TextDocumentWindowScaler(
            plan: { magnification in
                sizer.planTextDocumentScale(
                    window: window,
                    magnification: magnification,
                    display: display
                )
            },
            commit: { plan in
                sizer.commitTextDocumentScale(
                    window: window,
                    plan: plan,
                    display: display
                )
            }
        )
        let hostingView = NSHostingView(rootView: TextZoomHarness(
            document: document,
            controls: controls,
            windowScaler: windowScaler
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
        window.makeKeyAndOrderFront(nil)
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
        condition: @escaping @MainActor () async -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(3))
        while await !condition(), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        if await !condition() { Issue.record("Timed out waiting for \(description)") }
    }

    @MainActor
    func waitForSettledViewport(
        in webView: TextDocumentWebView,
        magnification: CGFloat,
        description: String
    ) async throws {
        try await waitUntil(description) {
            guard webView.isDocumentViewportSettled,
                  abs(webView.magnification - magnification) < 0.000_01,
                  let geometry = try? await viewportGeometry(in: webView)
            else { return false }
            let physicalScale = Double(
                webView.magnification * (webView.window?.backingScaleFactor ?? 1)
            )
            return geometry.appliedRevision > 0
                && geometry.preparedRevision == 0
                && abs(geometry.scrollerWidth - geometry.visualWidth) * physicalScale <= 1
                && abs(geometry.scrollerHeight - geometry.visualHeight) * physicalScale <= 1
        }
    }

    @MainActor
    func layoutMetrics(in webView: WKWebView) async throws -> MarkdownLayoutMetrics {
        let json = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            """
            JSON.stringify((() => {
              const article = document.querySelector('.cm-content').getBoundingClientRect();
              const heading = document.querySelector('.oneview-heading-1').getBoundingClientRect();
              const quote = document.querySelector('.oneview-blockquote').getBoundingClientRect();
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
            "String(window.OneViewDocumentBridge.inspect().editor.editable)"
        ) == "true"
    }

    @MainActor
    func viewportGeometry(in webView: WKWebView) async throws -> TextViewportGeometry {
        let json = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            """
            JSON.stringify((() => {
              const state = window.OneViewDocumentBridge.viewportState();
              const scroller = document.querySelector('.cm-scroller');
              const page = document.querySelector('.cm-content');
              const scrollerRect = scroller.getBoundingClientRect();
              const pageRect = page.getBoundingClientRect();
              const visual = window.visualViewport;
              return {
                appliedRevision: state.appliedRevision,
                preparedRevision: state.preparedRevision,
                visualWidth: visual.width,
                visualHeight: visual.height,
                scrollerWidth: scrollerRect.width,
                scrollerHeight: scrollerRect.height,
                pageWidth: page.offsetWidth,
                clientWidth: scroller.clientWidth,
                scrollWidth: scroller.scrollWidth,
                horizontalScrollRange: scroller.scrollWidth - scroller.clientWidth,
                scrollRemainderX: state.scrollRemainderX,
                scrollRemainderY: state.scrollRemainderY,
                pageIntersectsViewport: pageRect.right > scrollerRect.left
                  && pageRect.left < scrollerRect.right
                  && pageRect.bottom > scrollerRect.top
                  && pageRect.top < scrollerRect.bottom
              };
            })())
            """
        )
        return try JSONDecoder().decode(
            TextViewportGeometry.self,
            from: #require(json.data(using: .utf8))
        )
    }

    @MainActor
    func textPoint(_ token: String, in webView: WKWebView) async throws -> TextViewportPoint {
        let data = try JSONEncoder().encode(token)
        let encodedToken = try #require(String(data: data, encoding: .utf8))
        let json = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            """
            JSON.stringify((() => {
              const token = \(encodedToken);
              const scroller = document.querySelector('.cm-scroller');
              const scrollerRect = scroller.getBoundingClientRect();
              const walker = document.createTreeWalker(
                document.querySelector('.cm-content'),
                NodeFilter.SHOW_TEXT
              );
              let node = null;
              let offset = -1;
              while ((node = walker.nextNode())) {
                offset = node.data.indexOf(token);
                if (offset >= 0) break;
              }
              if (!node || offset < 0) return null;
              const range = document.createRange();
              range.setStart(node, offset);
              range.setEnd(node, offset + 1);
              const rect = range.getBoundingClientRect();
              const contentRect = document.querySelector('.cm-content').getBoundingClientRect();
              const screenX = rect.left - scrollerRect.left;
              const screenY = rect.top + rect.height / 2 - scrollerRect.top;
              return {
                screenX,
                screenY,
                documentX: rect.left - contentRect.left,
                documentY: rect.top + rect.height / 2 - contentRect.top,
                viewportWidth: window.visualViewport.width,
                viewportHeight: window.visualViewport.height,
                isInsideViewport: screenX >= 0 && screenX <= scrollerRect.width
                  && screenY >= 0 && screenY <= scrollerRect.height
              };
            })())
            """
        )
        return try JSONDecoder().decode(
            TextViewportPoint.self,
            from: #require(json.data(using: .utf8))
        )
    }
}

struct TextViewportGeometry: Codable, Equatable {
    let appliedRevision: Int
    let preparedRevision: Int
    let visualWidth: Double
    let visualHeight: Double
    let scrollerWidth: Double
    let scrollerHeight: Double
    let pageWidth: Double
    let clientWidth: Double
    let scrollWidth: Double
    let horizontalScrollRange: Double
    let scrollRemainderX: Double
    let scrollRemainderY: Double
    let pageIntersectsViewport: Bool
}

struct TextViewportPoint: Codable {
    let screenX: Double
    let screenY: Double
    let documentX: Double
    let documentY: Double
    let viewportWidth: Double
    let viewportHeight: Double
    let isInsideViewport: Bool
}

struct MarkdownLayoutMetrics: Equatable {
    let articleWidth: Double
    let headingWidth: Double
    let quoteY: Double

    func isApproximatelyEqual(to other: Self, tolerance: Double = 0.01) -> Bool {
        abs(articleWidth - other.articleWidth) < tolerance
            && abs(headingWidth - other.headingWidth) < tolerance
            && abs(quoteY - other.quoteY) < tolerance
    }

    func hasStableWidths(comparedTo other: Self, tolerance: Double = 0.01) -> Bool {
        abs(articleWidth - other.articleWidth) < tolerance
            && abs(headingWidth - other.headingWidth) < tolerance
    }
}

@MainActor
struct TextZoomFixture {
    let window: NSWindow
    let controls: ViewerControls
}

private struct TextZoomHarness: View {
    @ObservedObject var document: EditableTextDocument
    @ObservedObject var controls: ViewerControls
    let windowScaler: TextDocumentWindowScaler

    var body: some View {
        TextDocumentFixtureView(
            source: document.source,
            presentationProfile: document.format.presentationProfile,
            documentURL: document.url,
            isEditable: true,
            command: controls.command,
            windowScaler: windowScaler,
            replaceSource: document.replaceSource
        )
        .ignoresSafeArea()
    }
}
