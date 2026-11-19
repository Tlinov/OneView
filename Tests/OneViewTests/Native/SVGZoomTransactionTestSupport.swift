import AppKit
import Foundation
@testable import OneView
@testable import OneViewApplication
import Testing
@preconcurrency import WebKit

@MainActor
final class SVGViewportTransactionHarness {
    let webView: WKWebView
    let canvasView: SVGCanvasView
    let transaction: SVGViewportTransaction

    init(
        frameProbe: WebKitFrameProbe,
        readinessPolicy: SVGReadinessPolicy
    ) {
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 240, height: 120))
        canvasView = SVGCanvasView(webView: webView)
        canvasView.frame = CGRect(x: 0, y: 0, width: 240, height: 120)
        canvasView.layoutSubtreeIfNeeded()
        transaction = SVGViewportTransaction(
            webView: webView,
            canvasView: canvasView,
            frameProbe: frameProbe,
            readinessPolicy: readinessPolicy
        )
    }
}

@MainActor
final class SVGZoomHarness {
    let viewport = CGSize(width: 400, height: 200)
    let fixture: LiveSVGFixture
    let presentation: SVGPresentationController
    let scrollView: ImageCanvasScrollView
    let window: NSWindow

    var physicalPixelTolerance: CGFloat {
        1 / max(window.backingScaleFactor, 1) + 0.001
    }

    private init(
        fixture: LiveSVGFixture,
        presentation: SVGPresentationController,
        scrollView: ImageCanvasScrollView,
        window: NSWindow
    ) {
        self.fixture = fixture
        self.presentation = presentation
        self.scrollView = scrollView
        self.window = window
    }

    static func make(
        autoplay: Bool,
        readinessPolicy: SVGReadinessPolicy = .production
    ) async throws -> SVGZoomHarness {
        let fixture = try LiveSVGFixture()
        let presentation = try SVGPresentationController(
            source: SVGPreparedSourceLoader.loadSynchronously(fixture.url),
            autoplay: autoplay,
            readinessPolicy: readinessPolicy
        )
        let viewport = CGSize(width: 400, height: 200)
        let window = NSWindow(
            contentRect: CGRect(origin: CGPoint(x: 100, y: 100), size: viewport),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        let scrollView = ImageCanvasScrollView(frame: CGRect(origin: .zero, size: viewport))
        scrollView.contentScalingMode = .documentResize
        scrollView.documentView = presentation.canvasView
        scrollView.updateImagePointSize(presentation.source.sourceGeometry.size)
        window.contentView = scrollView
        window.makeKeyAndOrderFront(nil)
        try await presentation.prepare()
        scrollView.layoutSubtreeIfNeeded()
        scrollView.fitImage()
        return SVGZoomHarness(
            fixture: fixture,
            presentation: presentation,
            scrollView: scrollView,
            window: window
        )
    }

    func cleanUp() {
        presentation.invalidate()
        window.orderOut(nil)
        fixture.cleanUp()
    }

    func pinch(_ phase: NSEvent.Phase, magnification: CGFloat, anchor: CGPoint) {
        scrollView.handleMagnificationGesture(
            phase: phase,
            magnification: magnification,
            centeredAt: anchor
        )
    }

    func enableWindowResizing() {
        scrollView.windowScaler = viewerWindowScalerFixture(
            plan: { [weak self] factor in
                guard let self else { return nil }
                let current = scrollView.contentSize
                let size = CGSize(width: current.width * factor, height: current.height * factor)
                return ViewerWindowSizingPolicy().pixelAlignedFrame(
                    CGRect(origin: .zero, size: size), backingScale: window.backingScaleFactor
                ).size
            },
            commit: { [weak self] target in
                guard let self else { return target }
                window.setContentSize(target)
                scrollView.layoutSubtreeIfNeeded()
                return scrollView.contentSize
            }
        )
    }

    func expectCoversWindow(_ renderedSize: CGSize) {
        let viewport = scrollView.contentSize
        #expect(renderedSize.width >= viewport.width)
        #expect(renderedSize.height >= viewport.height)
        #expect(renderedSize.width - viewport.width <= physicalPixelTolerance)
        #expect(renderedSize.height - viewport.height <= physicalPixelTolerance)
    }

    func expectStableLiveCompositor() async throws {
        let metrics = try await viewportMetrics()
        #expect(presentation.canvasView.frame.size == viewport)
        #expect(abs(presentation.canvasView.renderingMagnification - 1) < 0.001)
        #expect(abs(metrics.width - 400) < 0.01)
        #expect(abs(metrics.height - 200) < 0.01)
        #expect(abs(scrollView.magnification - scrollView.presentationMagnification) < 0.001)
    }

    func observeBufferAndExactTarget(_ target: CGFloat) async -> Bool {
        await waitForExactTarget(target)
            && presentation.canvasView.lastZoomRefinementUsedBuffer
    }

    func waitForExactTarget(
        _ target: CGFloat,
        timeout: Duration = .seconds(3)
    ) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while ContinuousClock.now < deadline {
            if isExactTarget(target) { return true }
            try? await Task.sleep(for: .milliseconds(2))
        }
        return false
    }

    func viewportMetrics() async throws -> (width: CGFloat, height: CGFloat) {
        let value = try await presentation.evaluateInSVGDocument(
            """
            (() => {
              const viewport = window.visualViewport;
              return {
                width: viewport?.width ?? window.innerWidth,
                height: viewport?.height ?? window.innerHeight
              };
            })()
            """
        )
        let payload = try #require(value as? [String: Any])
        let width = try #require(payload["width"] as? NSNumber)
        let height = try #require(payload["height"] as? NSNumber)
        return (CGFloat(width.doubleValue), CGFloat(height.doubleValue))
    }

    func smilPosition() async throws -> Double {
        let value = try await presentation.evaluateInSVGDocument(
            "document.getElementById('smil').cx.animVal.value"
        )
        return try #require(value as? NSNumber).doubleValue
    }

    private func isExactTarget(_ target: CGFloat) -> Bool {
        abs(presentation.canvasView.renderingMagnification - target) < 0.001
            && abs(scrollView.magnification - 1) < 0.001
            && !presentation.canvasView.hasMagnificationTransitionBuffer
    }
}
