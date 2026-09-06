import AppKit
import Foundation
@testable import OneView
import Testing
@preconcurrency import WebKit

@MainActor
final class SVGZoomHarness {
    let viewport = CGSize(width: 400, height: 200)
    let presentation: SVGPresentationController
    let scrollView: ImageCanvasScrollView
    let window: NSWindow
    private let fixtureCleanup: () -> Void

    var physicalPixelTolerance: CGFloat {
        1 / max(window.backingScaleFactor, 1) + 0.001
    }

    private init(
        presentation: SVGPresentationController,
        scrollView: ImageCanvasScrollView,
        window: NSWindow,
        fixtureCleanup: @escaping () -> Void
    ) {
        self.presentation = presentation
        self.scrollView = scrollView
        self.window = window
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

    private static func make(
        sourceURL: URL,
        autoplay: Bool,
        readinessPolicy: SVGReadinessPolicy,
        fixtureCleanup: @escaping () -> Void
    ) async throws -> SVGZoomHarness {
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
            presentation: presentation,
            scrollView: scrollView,
            window: window,
            fixtureCleanup: fixtureCleanup
        )
    }

    func cleanUp() {
        presentation.invalidate()
        window.orderOut(nil)
        fixtureCleanup()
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

    func expectLiveVectorTarget(_ target: CGFloat) async throws {
        let expectedSize = CGSize(width: 400 * target, height: 200 * target)
        #expect(abs(presentation.canvasView.frame.width - expectedSize.width) < 0.001)
        #expect(abs(presentation.canvasView.frame.height - expectedSize.height) < 0.001)
        #expect(presentation.canvasView.renderingView.magnification == 1)
        #expect(try await documentFillsResponsiveViewport())
        #expect(abs(scrollView.magnification - 1) < 0.001)
        #expect(scrollView.windowTargetViewport == nil)
        #expect(presentation.canvasView.renderingView.layer?.affineTransform().isIdentity == true)
    }

    func documentFillsResponsiveViewport() async throws -> Bool {
        let value = try await presentation.evaluateInSVGDocument(
            """
            (() => {
              const root = document.documentElement.getBoundingClientRect();
              return Math.abs(root.width - window.innerWidth) < 0.5
                && Math.abs(root.height - window.innerHeight) < 0.5;
            })()
            """
        )
        return value as? Bool == true
    }

    func waitForExactTarget(
        _ target: CGFloat,
        timeout: Duration = .seconds(3)
    ) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while ContinuousClock.now < deadline {
            let fillsViewport = await (try? documentFillsResponsiveViewport()) == true
            if isExactTarget(target), fillsViewport {
                return true
            }
            try? await Task.sleep(for: .milliseconds(2))
        }
        return false
    }

    func waitForSettlement(timeout: Duration = .seconds(3)) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while ContinuousClock.now < deadline {
            if await (try? documentFillsResponsiveViewport()) == true {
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

    func visibleSnapshot() async throws -> NSImage {
        let webView = presentation.canvasView.renderingView
        let visibleCanvasRect = presentation.canvasView.visibleRect.isEmpty
            ? presentation.canvasView.bounds
            : presentation.canvasView.visibleRect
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
        return presentation.canvasView.renderingView.magnification == 1
            && abs(presentation.canvasView.bounds.width - expectedSize.width) < 0.001
            && abs(presentation.canvasView.bounds.height - expectedSize.height) < 0.001
            && abs(scrollView.magnification - 1) < 0.001
    }
}

func svgSnapshotDifference(_ lhs: NSImage, _ rhs: NSImage) throws -> (mean: Double, max: Int) {
    var lhsRect = CGRect(origin: .zero, size: lhs.size)
    var rhsRect = CGRect(origin: .zero, size: rhs.size)
    let lhsImage = try #require(lhs.cgImage(forProposedRect: &lhsRect, context: nil, hints: nil))
    let rhsImage = try #require(rhs.cgImage(forProposedRect: &rhsRect, context: nil, hints: nil))
    #expect(lhsImage.width == rhsImage.width)
    #expect(lhsImage.height == rhsImage.height)
    #expect(lhsImage.bytesPerRow == rhsImage.bytesPerRow)
    let lhsData = try #require(lhsImage.dataProvider?.data as Data?)
    let rhsData = try #require(rhsImage.dataProvider?.data as Data?)
    #expect(lhsData.count == rhsData.count)
    guard lhsData.count == rhsData.count, !lhsData.isEmpty else { return (.infinity, 255) }
    var total = 0
    var maximum = 0
    for (left, right) in zip(lhsData, rhsData) {
        let delta = abs(Int(left) - Int(right))
        total += delta
        maximum = max(maximum, delta)
    }
    return (Double(total) / Double(lhsData.count), maximum)
}

func svgEdgeTransitionWidth(_ image: NSImage) throws -> Double {
    var imageRect = CGRect(origin: .zero, size: image.size)
    let cgImage = try #require(image.cgImage(forProposedRect: &imageRect, context: nil, hints: nil))
    let bitmap = NSBitmapImageRep(cgImage: cgImage)
    let centerX = bitmap.pixelsWide / 2
    let centerY = bitmap.pixelsHigh / 2
    let xRange = max(centerX - 12, 0) ... min(centerX + 12, bitmap.pixelsWide - 1)
    let yRange = max(centerY - 2, 0) ... min(centerY + 2, bitmap.pixelsHigh - 1)
    var transition = 0.0
    var rows = 0
    for pixelY in yRange {
        rows += 1
        for pixelX in xRange {
            guard let color = bitmap.colorAt(x: pixelX, y: pixelY)?.usingColorSpace(.deviceRGB) else {
                continue
            }
            let luminance = 0.2126 * color.redComponent
                + 0.7152 * color.greenComponent
                + 0.0722 * color.blueComponent
            let coverage = 1 - luminance
            transition += 4 * coverage * (1 - coverage)
        }
    }
    return transition / Double(max(rows, 1))
}
