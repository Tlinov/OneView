import AppKit
import Darwin
import Foundation
@testable import OneView
@testable import OneViewApplication
import SwiftUI
import Testing
import WebKit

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
        let window = UnconstrainedTextZoomWindow(
            contentRect: CGRect(x: 200, y: 150, width: 640, height: 720),
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        let sizer = ViewerPresentationGeometryController()
        let windowScaler = TextDocumentWindowScaler(
            plan: { request in
                sizer.planTextDocumentScale(
                    window: window,
                    magnification: request.magnification,
                    viewportAnchor: request.viewportAnchor,
                    screenAnchor: request.screenAnchor,
                    viewportInsets: request.viewportInsets,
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
        NativeEvidenceApplication.present(window)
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

private final class UnconstrainedTextZoomWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to _: NSScreen?) -> NSRect {
        frameRect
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
            readinessPolicy: TextPresentationReadinessPolicy(
                preparationTimeout: .seconds(15),
                firstExactFrameTimeout: .seconds(10),
                rollbackTimeout: .seconds(3)
            ),
            isEditable: true,
            command: controls.command,
            windowScaler: windowScaler,
            replaceSource: document.replaceSource
        )
        .ignoresSafeArea()
    }
}
