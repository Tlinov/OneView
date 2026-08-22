import AppKit
import Foundation
@testable import OneView
import Testing
@preconcurrency import WebKit

@Suite(.serialized)
struct SVGZoomTransactionIntegrationTests {
    @MainActor
    @Test func livePinchUsesOneStableCompositorUntilTheExactVectorFrameCommits() async throws {
        let harness = try await SVGZoomHarness.make(autoplay: false)
        defer { harness.cleanUp() }
        let anchor = CGPoint(x: 100, y: 50)

        harness.pinch(.began, magnification: 0.1, anchor: anchor)
        for magnification in [CGFloat(0.03), -0.03 / 1.03, 0.03, -0.03 / 1.03] {
            harness.pinch(.changed, magnification: magnification, anchor: anchor)
            try await harness.expectStableLiveCompositor()
        }

        let target = harness.scrollView.presentationMagnification
        harness.pinch(.ended, magnification: 0, anchor: anchor)
        #expect(await harness.observeBufferAndExactTarget(target))

        let expectedSize = CGSize(width: 400 * target, height: 200 * target)
        #expect(abs(harness.presentation.canvasView.frame.width - expectedSize.width) < 0.001)
        #expect(abs(harness.presentation.canvasView.frame.height - expectedSize.height) < 0.001)
        let expectedOrigin = CGPoint(
            x: expectedSize.width * 0.25 - harness.viewport.width * 0.25,
            y: expectedSize.height * 0.25 - harness.viewport.height * 0.25
        )
        #expect(abs(harness.scrollView.contentView.bounds.origin.x - expectedOrigin.x) < 0.5)
        #expect(abs(harness.scrollView.contentView.bounds.origin.y - expectedOrigin.y) < 0.5)
        let metrics = try await harness.viewportMetrics()
        #expect(abs(metrics.width - 400) < 1)
        #expect(abs(metrics.height - 200) < 1)
    }

    @MainActor
    @Test func rapidPinchReversalCoalescesToOneExactWebKitSurface() async throws {
        let harness = try await SVGZoomHarness.make(autoplay: true)
        defer { harness.cleanUp() }
        let firstTime = try await harness.smilPosition()
        let anchor = CGPoint(x: 160, y: 80)

        harness.pinch(.began, magnification: 0.5, anchor: anchor)
        harness.pinch(.ended, magnification: 0, anchor: anchor)
        harness.pinch(.began, magnification: -0.1, anchor: anchor)
        let finalTarget = harness.scrollView.presentationMagnification
        harness.pinch(.ended, magnification: 0, anchor: anchor)

        #expect(await harness.waitForExactTarget(finalTarget))
        let webViews = harness.presentation.canvasView.subviews.compactMap { $0 as? WKWebView }
        #expect(webViews.count == 1)
        #expect(abs(harness.presentation.canvasView.frame.width - 400 * finalTarget) < 0.001)
        #expect(abs(harness.presentation.canvasView.frame.height - 200 * finalTarget) < 0.001)
        try await Task.sleep(for: .milliseconds(80))
        #expect(try await abs(harness.smilPosition() - firstTime) > 0.01)
    }

    @MainActor
    @Test func livePinchScalesTheWindowAndCommittedSVGAsOneSurface() async throws {
        let harness = try await SVGZoomHarness.make(autoplay: false)
        defer { harness.cleanUp() }
        harness.enableWindowResizing()
        let anchor = CGPoint(x: 100, y: 50)

        harness.pinch(.began, magnification: 0.1, anchor: anchor)
        let target = harness.scrollView.presentationMagnification
        let liveRect = harness.presentation.canvasView.convert(
            harness.presentation.canvasView.bounds,
            to: harness.scrollView
        )
        harness.expectCoversWindow(liveRect.size)
        #expect(harness.presentation.canvasView.frame.size == harness.viewport)
        #expect(abs(harness.presentation.canvasView.renderingMagnification - 1) < 0.001)

        harness.pinch(.ended, magnification: 0, anchor: anchor)
        #expect(await harness.observeBufferAndExactTarget(target))
        harness.expectCoversWindow(harness.presentation.canvasView.frame.size)
    }

    @MainActor
    @Test func twentyAlternatingPinchesLeaveOneExactSurfaceAndNoBuffer() async throws {
        let harness = try await SVGZoomHarness.make(autoplay: false)
        defer { harness.cleanUp() }
        let anchor = CGPoint(x: 120, y: 70)

        for index in 0 ..< 20 {
            let magnification = index.isMultiple(of: 2) ? CGFloat(0.08) : -0.04
            harness.pinch(.began, magnification: magnification, anchor: anchor)
            let target = harness.scrollView.presentationMagnification
            harness.pinch(.ended, magnification: 0, anchor: anchor)
            #expect(await harness.waitForExactTarget(target))
        }

        #expect(harness.presentation.canvasView.subviews.count == 2)
        #expect(
            harness.presentation.canvasView.subviews.compactMap { $0 as? WKWebView }.count == 1
        )
    }
}

@MainActor
private final class SVGZoomHarness {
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

    static func make(autoplay: Bool) async throws -> SVGZoomHarness {
        let fixture = try LiveSVGFixture()
        let presentation = try SVGPresentationController(
            document: SVGDocumentLoader.loadSynchronously(fixture.url),
            autoplay: autoplay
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
        scrollView.updateImagePointSize(presentation.document.sourceGeometry.size)
        window.contentView = scrollView
        window.orderFrontRegardless()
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
                return CGSize(width: current.width * factor, height: current.height * factor)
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

    func waitForExactTarget(_ target: CGFloat) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(1))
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
