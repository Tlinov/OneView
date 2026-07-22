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
    @Test func windowGrowthKeepsTheDocumentCenteredInsteadOfFollowingThePointer() async throws {
        let fixture = makeFixture(
            format: .markdown,
            source: "# Stable anchor\n\nFirst paragraph.\n\nSecond paragraph.\n\nThird paragraph."
        )
        defer { fixture.window.orderOut(nil) }
        let webView = try await waitForSubview(NavigationAwareMarkdownWebView.self, in: fixture.window)
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "anchored zoom document"
        ) { $0.commitCount >= 1 }
        fixture.window.setFrameOrigin(CGPoint(x: 500, y: 200))
        fixture.window.contentView?.layoutSubtreeIfNeeded()
        let viewportCenter = CGPoint(x: webView.bounds.midX, y: webView.bounds.midY)
        let windowCenter = webView.convert(viewportCenter, to: nil)
        let screenCenter = fixture.window.convertPoint(toScreen: windowCenter)
        let viewAnchor = CGPoint(x: webView.bounds.width * 0.3, y: webView.bounds.height * 0.4)
        let windowAnchor = webView.convert(viewAnchor, to: nil)
        let screenAnchor = fixture.window.convertPoint(toScreen: windowAnchor)
        let before = try await documentPoint(at: screenCenter, in: webView)
        let frameCenter = CGPoint(x: fixture.window.frame.midX, y: fixture.window.frame.midY)

        webView.zoomDocument(by: 1.25, screenAnchor: screenAnchor)
        try await waitUntil("anchored text zoom") { webView.magnification > 1.2 }
        let after = try await documentPoint(at: screenCenter, in: webView)

        #expect(abs(fixture.window.frame.midX - frameCenter.x) < 1)
        #expect(abs(fixture.window.frame.midY - frameCenter.y) < 1)
        #expect(hypot(after.x - before.x, after.y - before.y) < 1)
    }

    @MainActor
    @Test func screenConstrainedGrowthKeepsTheDocumentFixedAtTheStationaryWindowEdge() async throws {
        let fixture = makeFixture(
            format: .markdown,
            source: "# Stable edge\n\nFirst paragraph.\n\nSecond paragraph.\n\nThird paragraph."
        )
        defer { fixture.window.orderOut(nil) }
        let webView = try await waitForSubview(NavigationAwareMarkdownWebView.self, in: fixture.window)
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "screen-constrained zoom document"
        ) { $0.commitCount >= 1 }
        let frame = fixture.window.frame
        fixture.window.setFrameOrigin(CGPoint(x: 500, y: 1425 - frame.height))
        fixture.window.contentView?.layoutSubtreeIfNeeded()
        let screenAnchor = CGPoint(x: fixture.window.frame.midX, y: fixture.window.frame.maxY)
        let before = try await documentPoint(at: screenAnchor, in: webView)

        webView.zoomDocument(by: 1.25, screenAnchor: CGPoint(x: 700, y: 700))
        try await waitUntil("screen-constrained text zoom") { webView.magnification > 1.2 }
        let after = try await documentPoint(at: screenAnchor, in: webView)

        #expect(abs(fixture.window.frame.maxY - 1425) < 1)
        #expect(hypot(after.x - before.x, after.y - before.y) < 1)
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
                sizer.zoom(
                    window: window,
                    factor: factor,
                    display: display
                )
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

    @MainActor
    private func documentPoint(
        at screenPoint: CGPoint,
        in webView: NavigationAwareMarkdownWebView
    ) async throws -> CGPoint {
        let window = try #require(webView.window)
        let windowPoint = window.convertPoint(fromScreen: screenPoint)
        let viewPoint = webView.convert(windowPoint, from: nil)
        let scale = max(webView.magnification, 0.01)
        let clientX = viewPoint.x / scale
        let clientY = (webView.isFlipped ? viewPoint.y : webView.bounds.height - viewPoint.y) / scale
        let json = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            "JSON.stringify({x: \(clientX) + window.scrollX, y: \(clientY) + window.scrollY})"
        )
        let data = try #require(json.data(using: .utf8))
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Double])
        return try CGPoint(
            x: #require(object["x"]),
            y: #require(object["y"])
        )
    }
}

struct TextDocumentZoomControllerTests {
    @Test func magnificationGestureKeepsOneScreenAnchorUntilItEnds() throws {
        let controller = TextDocumentZoomController()
        let initialAnchor = CGPoint(x: 320, y: 480)
        let began = try #require(controller.magnificationStep(
            phase: .began,
            magnification: 0.1,
            screenAnchor: initialAnchor
        ))
        let changed = try #require(controller.magnificationStep(
            phase: .changed,
            magnification: 0.1,
            screenAnchor: CGPoint(x: 410, y: 570)
        ))

        #expect(began.screenAnchor == initialAnchor)
        #expect(changed.screenAnchor == initialAnchor)
        #expect(controller.magnificationStep(
            phase: .ended,
            magnification: 0,
            screenAnchor: CGPoint(x: 410, y: 570)
        ) == nil)

        let nextGesture = try #require(controller.magnificationStep(
            phase: .changed,
            magnification: 0.1,
            screenAnchor: CGPoint(x: 600, y: 700)
        ))
        #expect(nextGesture.screenAnchor == CGPoint(x: 600, y: 700))
    }

    @Test func detailZoomReturnsToTheWindowBoundaryBeforeShrinkingTheWindow() throws {
        let controller = TextDocumentZoomController()
        var windowScale: CGFloat = 1
        var windowCalls = 0
        let resizeWindow: ViewerWindowZoomHandler = { factor in
            windowCalls += 1
            guard windowScale < 1.25 || factor < 1 else { return nil }
            let previous = windowScale
            windowScale *= factor
            return ViewerWindowZoomTransition(
                contentSize: CGSize(width: 700, height: 900),
                scaleFactor: windowScale / previous,
                screenAnchor: CGPoint(x: 800, y: 700)
            )
        }

        let coupled = try #require(controller.target(
            factor: 1.25,
            currentMagnification: 1,
            resizeWindow: resizeWindow
        ))
        let detailed = try #require(controller.target(
            factor: 1.25,
            currentMagnification: coupled.magnification,
            resizeWindow: resizeWindow
        ))
        let returnedToBoundary = try #require(controller.target(
            factor: 0.8,
            currentMagnification: detailed.magnification,
            resizeWindow: resizeWindow
        ))

        #expect(coupled.magnification == 1.25)
        #expect(detailed.magnification == 1.5625)
        #expect(returnedToBoundary.magnification == coupled.magnification)
        #expect(coupled.resizedWindow == true)
        #expect(detailed.resizedWindow == false)
        #expect(windowCalls == 2)

        let shrunken = controller.target(
            factor: 0.8,
            currentMagnification: returnedToBoundary.magnification,
            resizeWindow: resizeWindow
        )
        #expect(abs((shrunken?.magnification ?? 0) - 1) < 0.001)
        #expect(shrunken?.resizedWindow == true)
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
    let resizeWindow: ViewerWindowZoomHandler

    var body: some View {
        TextDocumentCanvas(
            document: document,
            command: controls.command,
            resizeWindow: resizeWindow
        )
        .ignoresSafeArea()
    }
}
