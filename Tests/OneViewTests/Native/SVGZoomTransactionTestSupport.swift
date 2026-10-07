import AppKit
import Foundation
@testable import OneView
@testable import OneViewApplication
import Testing
@preconcurrency import WebKit

@MainActor
final class SVGZoomHarness {
    let viewport = CGSize(width: 400, height: 200)
    let presentation: SVGPresentationController
    let scrollView: ImageCanvasScrollView
    let window: NSWindow
    private let geometry: ViewerPresentationGeometryController
    private let fixtureCleanup: () -> Void
    private(set) var windowPlanCount = 0
    private(set) var windowCommitCount = 0
    private(set) var windowFrameConfirmationCount = 0
    private(set) var committedWindowMagnification = CGFloat(1)
    private var rejectsWindowFrameConfirmation = false
    private var windowFrameConfirmationDelay: Duration?

    var physicalPixelTolerance: CGFloat {
        1 / max(window.backingScaleFactor, 1) + 0.001
    }

    var logicalViewportTolerance: CGFloat {
        physicalPixelTolerance / max(presentation.canvasView.renderingScale, 0.001)
    }

    var logicalRendererViewport: CGSize {
        let viewport = presentation.canvasView.nativeSurfaceGeometry.rendererViewport
        let scale = max(presentation.canvasView.renderingScale, 0.001)
        return CGSize(width: viewport.width / scale, height: viewport.height / scale)
    }

    private init(
        presentation: SVGPresentationController,
        scrollView: ImageCanvasScrollView,
        window: NSWindow,
        geometry: ViewerPresentationGeometryController,
        fixtureCleanup: @escaping () -> Void
    ) {
        self.presentation = presentation
        self.scrollView = scrollView
        self.window = window
        self.geometry = geometry
        self.fixtureCleanup = fixtureCleanup
    }

    static func make(
        autoplay: Bool,
        readinessPolicy: SVGReadinessPolicy = .production
    ) async throws -> SVGZoomHarness {
        let fixture = try LiveSVGFixture()
        return try await make(
            sourceURL: fixture.url,
            autoplay: autoplay,
            readinessPolicy: readinessPolicy,
            fixtureCleanup: fixture.cleanUp
        )
    }

    static func makeVectorDetail(
        readinessPolicy: SVGReadinessPolicy = .production
    ) async throws -> SVGZoomHarness {
        let fixture = try VectorDetailSVGFixture()
        return try await make(
            sourceURL: fixture.url,
            autoplay: false,
            readinessPolicy: readinessPolicy,
            fixtureCleanup: fixture.cleanUp
        )
    }

    static func makeLandmarks(rootTransform: String = "") async throws -> SVGZoomHarness {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("svg-landmarks-\(UUID()).svg")
        try Data(
            """
            <svg xmlns="http://www.w3.org/2000/svg" width="100%" height="100%" viewBox="0 0 400 200"
                 style="transform: \(rootTransform.isEmpty ? "none" : rootTransform)">
              <rect width="100%" height="100%" fill="white"/>
              <rect x="326" y="44" width="4" height="4" fill="red"/>
              <rect x="240" y="88" width="4" height="4" fill="lime"/>
            </svg>
            """.utf8
        ).write(to: url)
        return try await make(
            sourceURL: url, autoplay: false, readinessPolicy: .production,
            fixtureCleanup: { try? FileManager.default.removeItem(at: url) }
        )
    }

    private static func make(
        sourceURL: URL,
        autoplay: Bool,
        readinessPolicy: SVGReadinessPolicy,
        fixtureCleanup: @escaping () -> Void
    ) async throws -> SVGZoomHarness {
        NativeTestApplication.prepareForVisibleEvidence()
        let presentation = try SVGPresentationController(
            source: SVGPreparedSourceLoader.loadSynchronously(sourceURL),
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
        window.isReleasedWhenClosed = false
        let scrollView = ImageCanvasScrollView(frame: CGRect(origin: .zero, size: viewport))
        scrollView.contentScalingMode = .documentResize
        scrollView.documentView = presentation.canvasView
        scrollView.updateImagePointSize(presentation.source.sourceGeometry.size)
        window.contentView = scrollView
        let display = try #require(ViewerDisplayContext(window: window))
        window.setFrameOrigin(CGPoint(
            x: display.visibleFrame.midX - window.frame.width / 2,
            y: display.visibleFrame.midY - window.frame.height / 2
        ))
        NativeTestApplication.present(window)
        let displayDeadline = ContinuousClock.now.advanced(by: .seconds(1))
        while window.backingScaleFactor != display.backingScale, ContinuousClock.now < displayDeadline {
            try await Task.sleep(for: .milliseconds(2))
        }
        try #require(window.backingScaleFactor == display.backingScale)
        let geometry = ViewerPresentationGeometryController()
        geometry.attach(to: window)
        // Fit into this fixture's viewport through the real owner. Window zoom
        // subsequently uses the actual screen bounds and backing scale.
        _ = try #require(geometry.fit(
            window: window,
            assetID: sourceURL,
            sourceGeometry: presentation.source.sourceGeometry,
            display: ViewerDisplayContext(visibleFrame: window.frame, backingScale: display.backingScale)
        ))
        try await presentation.prepare()
        scrollView.layoutSubtreeIfNeeded()
        scrollView.fitImage()
        return SVGZoomHarness(
            presentation: presentation,
            scrollView: scrollView,
            window: window,
            geometry: geometry,
            fixtureCleanup: fixtureCleanup
        )
    }
}

extension SVGZoomHarness {
    func cleanUp() {
        presentation.invalidate()
        window.orderOut(nil)
        window.close()
        fixtureCleanup()
    }

    func pinch(_ phase: NSEvent.Phase, magnification: CGFloat, anchor: CGPoint) {
        scrollView.handleMagnificationGesture(
            phase: phase,
            magnification: magnification,
            centeredAt: anchor
        )
    }

    func pinch(
        _ phase: NSEvent.Phase,
        magnification: CGFloat,
        atScreenPoint screenPoint: CGPoint
    ) {
        let windowPoint = window.convertPoint(fromScreen: screenPoint)
        let documentPoint = presentation.canvasView.convert(windowPoint, from: nil)
        pinch(phase, magnification: magnification, anchor: documentPoint)
    }

    func enableWindowResizing() {
        let confirmation = presentation.canvasView.confirmWindowFrame
        presentation.canvasView.confirmWindowFrame = { [weak self] request in
            self?.windowFrameConfirmationCount += 1
            if self?.rejectsWindowFrameConfirmation == true {
                throw PresentationPreparationError.renderingFailed
            }
            if let delay = self?.windowFrameConfirmationDelay {
                try await Task.sleep(for: delay)
            }
            guard let confirmation else { throw PresentationPreparationError.renderingFailed }
            try await confirmation(request)
        }
        let native = geometry.windowScaler(for: window, display: ViewerDisplayContext(window: window))
        scrollView.windowScaler = ViewerWindowScaler(
            plan: { [weak self] factor, screenAnchor in
                guard let self else { return nil }
                windowPlanCount += 1
                return native.plan(factor, screenAnchor)
            },
            commit: { [weak self] plan in
                guard let self, let transition = native.commit(plan) else { return nil }
                windowCommitCount += 1
                scrollView.layoutSubtreeIfNeeded()
                committedWindowMagnification = plan.magnification
                return transition
            }
        )
    }

    func rejectWindowFrameConfirmations() {
        rejectsWindowFrameConfirmation = true
    }

    func delayWindowFrameConfirmations(by delay: Duration) {
        windowFrameConfirmationDelay = delay
    }

    func expectCoversWindow() {
        let viewport = scrollView.contentSize
        let canvas = presentation.canvasView
        let visible = canvas.visibleRect.intersection(canvas.bounds).size
        #expect(abs(visible.width - viewport.width) <= physicalPixelTolerance)
        #expect(abs(visible.height - viewport.height) <= physicalPixelTolerance)
    }

    func screenPoint(
        atNormalizedDocumentPosition position: CGPoint
    ) -> CGPoint {
        let canvas = presentation.canvasView
        let documentPoint = CGPoint(
            x: canvas.bounds.width * position.x,
            y: canvas.bounds.height * position.y
        )
        return window.convertPoint(
            toScreen: canvas.convert(documentPoint, to: nil)
        )
    }

    func expectLiveVectorTarget(_ target: CGFloat) async throws {
        let expectedSize = CGSize(width: 400 * target, height: 200 * target)
        #expect(abs(presentation.canvasView.frame.width - expectedSize.width) < 0.001)
        #expect(abs(presentation.canvasView.frame.height - expectedSize.height) < 0.001)
        #expect(abs(presentation.canvasView.renderingScale - target) < 0.001)
        #expect(try await documentKeepsLogicalExtent())
        #expect(abs(scrollView.magnification - 1) < 0.001)
        #expect(scrollView.windowTargetViewport == nil)
        #expect(presentation.canvasView.renderingView.layer?.affineTransform().isIdentity == true)
    }

    func documentKeepsLogicalExtent() async throws -> Bool {
        let value = try await presentation.evaluateInSVGDocument(
            """
            (() => {
              const root = document.documentElement.getBoundingClientRect();
              return Math.abs(root.width - 400) < 0.01
                && Math.abs(root.height - 200) < 0.01;
            })()
            """
        )
        return value as? Bool == true
    }

    func documentFillsVisibleViewport() async throws -> Bool {
        let canvas = presentation.canvasView
        let scale = max(canvas.renderingScale, 0.001)
        let visibleFrame = canvas.nativeSurfaceGeometry.visibleFrame
        let rendererViewport = logicalRendererViewport
        let value = try await presentation.evaluateInSVGDocument(
            """
            (() => {
              const root = document.documentElement.getBoundingClientRect();
              const viewport = window.visualViewport;
              const tolerance = \(logicalViewportTolerance);
              return {
                matches: Math.abs(root.width - 400) <= tolerance
                  && Math.abs(root.height - 200) <= tolerance
                  && Math.abs(root.width - \(visibleFrame.width / scale)) <= tolerance
                  && Math.abs(root.height - \(visibleFrame.height / scale)) <= tolerance
                  && Math.abs((viewport?.width ?? window.innerWidth) - \(rendererViewport.width)) <= tolerance
                  && Math.abs((viewport?.height ?? window.innerHeight) - \(rendererViewport.height)) <= tolerance,
                rootWidth: root.width,
                rootHeight: root.height,
                innerWidth: window.innerWidth,
                innerHeight: window.innerHeight,
                visualWidth: viewport?.width,
                visualHeight: viewport?.height
              };
            })()
            """
        )
        return (value as? [String: Any])?["matches"] as? Bool == true
    }

    func waitForExactTarget(
        _ target: CGFloat,
        timeout: Duration = .seconds(3)
    ) async -> Bool {
        if isExactTarget(target) {
            _ = try? await visibleSnapshot()
        }
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while ContinuousClock.now < deadline {
            let fillsViewport = await (try? documentFillsVisibleViewport()) == true
            if isExactTarget(target), fillsViewport {
                return true
            }
            try? await Task.sleep(for: .milliseconds(2))
        }
        let metrics = try? await viewportMetrics()
        print(
            "SVG target \(target): canvas=\(presentation.canvasView.bounds.size), "
                + "scale=\(presentation.canvasView.renderingScale), viewport=\(String(describing: metrics)), "
                + "backing=\(window.backingScaleFactor), window=\(window.frame)"
        )
        return false
    }

    func waitForWindowCommit(timeout: Duration = .seconds(3)) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while ContinuousClock.now < deadline {
            if windowCommitCount == 1, scrollView.deferredWindowZoomState == nil {
                return true
            }
            try? await Task.sleep(for: .milliseconds(2))
        }
        return false
    }

    func waitForRejectedWindowCommit(timeout: Duration = .seconds(3)) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while ContinuousClock.now < deadline {
            let rejected = windowFrameConfirmationCount == 1
                && windowCommitCount == 0
                && scrollView.deferredWindowZoomState == nil
            if rejected {
                return true
            }
            try? await Task.sleep(for: .milliseconds(2))
        }
        return false
    }

    func waitForWindowFrameConfirmationCount(
        _ expectedCount: Int,
        timeout: Duration = .seconds(3)
    ) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while ContinuousClock.now < deadline {
            if windowFrameConfirmationCount == expectedCount { return true }
            try? await Task.sleep(for: .milliseconds(2))
        }
        return false
    }

    func waitForSettlement(timeout: Duration = .seconds(3)) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while ContinuousClock.now < deadline {
            if await (try? documentFillsVisibleViewport()) == true {
                return true
            }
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

    func visibleSnapshot(rectangle: CGRect? = nil) async throws -> NSImage {
        let webView = presentation.canvasView.renderingView
        let visibleCanvasRect = rectangle ?? (presentation.canvasView.visibleRect.isEmpty
            ? presentation.canvasView.bounds : presentation.canvasView.visibleRect)
        let configuration = WKSnapshotConfiguration()
        configuration.rect = webView.convert(
            visibleCanvasRect,
            from: presentation.canvasView
        ).intersection(webView.bounds)
        configuration.afterScreenUpdates = true
        return try await WebKitFrameProbe().snapshot(
            of: webView,
            configuration: configuration,
            timeout: .seconds(2)
        )
    }

    private func isExactTarget(_ target: CGFloat) -> Bool {
        let expectedSize = CGSize(width: 400 * target, height: 200 * target)
        return abs(presentation.canvasView.renderingScale - target) < 0.001
            && abs(presentation.canvasView.bounds.width - expectedSize.width) < 0.001
            && abs(presentation.canvasView.bounds.height - expectedSize.height) < 0.001
            && abs(scrollView.magnification - 1) < 0.001
    }
}
