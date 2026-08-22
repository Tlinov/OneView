import AppKit
@preconcurrency import WebKit

/// WebKit applies its native frame and magnification on separate compositor
/// turns. This transaction keeps the last exact vector frame visible while the
/// one live WKWebView settles on the next exact frame.
@MainActor
final class SVGViewportTransaction {
    private struct ViewportMetrics {
        let width: CGFloat
        let height: CGFloat
        let scale: CGFloat
    }

    private weak var webView: WKWebView?
    private weak var canvasView: SVGCanvasView?
    private var refinementTask: Task<Void, Never>?
    private var transitionView: NSImageView?
    private var revision: UInt64 = 0
    private var isInvalidated = false

    private(set) var layoutMagnification: CGFloat = 1
    private(set) var lastRefinementUsedBuffer = false

    init(webView: WKWebView, canvasView: SVGCanvasView) {
        self.webView = webView
        self.canvasView = canvasView
    }

    var needsRefinement: Bool {
        transitionView != nil || refinementTask != nil
    }

    var hasTransitionBuffer: Bool {
        transitionView != nil
    }

    func setImmediately(_ magnification: CGFloat, centeredAt point: CGPoint) {
        guard magnification.isFinite, magnification > 0, !isInvalidated else { return }
        revision &+= 1
        refinementTask?.cancel()
        refinementTask = nil
        removeTransitionView()
        layoutMagnification = magnification
        lastRefinementUsedBuffer = false
        webView?.setMagnification(magnification, centeredAt: point)
    }

    func refine(
        to magnification: CGFloat,
        applyGeometry: @escaping @MainActor () -> CGPoint?,
        completion: @escaping @MainActor () -> Void
    ) {
        guard magnification.isFinite, magnification > 0, !isInvalidated else { return }
        revision &+= 1
        let requestRevision = revision
        lastRefinementUsedBuffer = transitionView != nil
        refinementTask?.cancel()
        refinementTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let signposter = PresentationInstrumentation.signposter
            let interval = signposter.beginInterval(
                "RefineVectorZoom",
                id: signposter.makeSignpostID()
            )
            defer { signposter.endInterval("RefineVectorZoom", interval) }
            if transitionView == nil {
                guard let snapshot = await waitForTransitionSnapshot(requestRevision) else {
                    return
                }
                installTransitionView(snapshot)
            }
            guard isCurrent(requestRevision) else { return }

            layoutMagnification = magnification
            guard let center = applyGeometry(),
                  let webView,
                  let canvasView
            else {
                removeTransitionView()
                refinementTask = nil
                completion()
                return
            }
            canvasView.layoutSubtreeIfNeeded()
            synchronizeTransitionViewFrame()
            webView.setMagnification(magnification, centeredAt: center)
            _ = await waitForExactFrame(
                magnification: magnification,
                revision: requestRevision
            )
            guard isCurrent(requestRevision) else { return }
            removeTransitionView()
            refinementTask = nil
            completion()
        }
    }

    func invalidate() {
        guard !isInvalidated else { return }
        isInvalidated = true
        revision &+= 1
        refinementTask?.cancel()
        refinementTask = nil
        removeTransitionView()
    }

    private func isCurrent(_ requestRevision: UInt64) -> Bool {
        !isInvalidated && revision == requestRevision && !Task.isCancelled
    }

    private func captureSnapshot(afterScreenUpdates: Bool) async -> NSImage? {
        guard let webView, webView.bounds.width > 0, webView.bounds.height > 0 else {
            return nil
        }
        let configuration = WKSnapshotConfiguration()
        configuration.rect = webView.bounds
        configuration.afterScreenUpdates = afterScreenUpdates
        for _ in 0 ..< 3 {
            if Task.isCancelled { return nil }
            guard let snapshot = try? await webView.takeSnapshot(configuration: configuration)
            else { continue }
            if snapshot.size.width > 0, snapshot.size.height > 0 {
                return snapshot
            }
            try? await Task.sleep(for: .milliseconds(8))
        }
        return nil
    }

    private func waitForTransitionSnapshot(_ requestRevision: UInt64) async -> NSImage? {
        while isCurrent(requestRevision) {
            if let snapshot = await captureSnapshot(afterScreenUpdates: false) { return snapshot }
            try? await Task.sleep(for: .milliseconds(16))
        }
        return nil
    }

    private func installTransitionView(_ image: NSImage) {
        guard transitionView == nil, let canvasView, let webView else { return }
        let view = NSImageView(frame: .zero)
        view.image = image
        view.imageScaling = .scaleAxesIndependently
        view.imageAlignment = .alignCenter
        view.animates = false
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.clear.cgColor
        view.layer?.magnificationFilter = .linear
        view.layer?.minificationFilter = .linear
        canvasView.addSubview(view, positioned: .above, relativeTo: webView)
        transitionView = view
        synchronizeTransitionViewFrame()
        lastRefinementUsedBuffer = true
    }

    private func removeTransitionView() {
        transitionView?.removeFromSuperview()
        transitionView = nil
    }

    private func waitForExactFrame(
        magnification: CGFloat,
        revision requestRevision: UInt64
    ) async -> Bool {
        while isCurrent(requestRevision) {
            let hasExactViewport = await viewportMetrics().map {
                viewportMatches($0, magnification: magnification)
            } ?? false
            if hasExactViewport, await captureSnapshot(afterScreenUpdates: true) != nil {
                return true
            }
            try? await Task.sleep(for: .milliseconds(8))
        }
        return false
    }

    private func viewportMetrics() async -> ViewportMetrics? {
        guard let webView else { return nil }
        let value = try? await webView.evaluateJavaScript(
            """
            (() => {
              const viewport = window.visualViewport;
              return {
                width: viewport?.width ?? window.innerWidth,
                height: viewport?.height ?? window.innerHeight,
                scale: viewport?.scale ?? 1
              };
            })()
            """
        )
        guard let payload = value as? [String: Any],
              let width = payload["width"] as? NSNumber,
              let height = payload["height"] as? NSNumber,
              let scale = payload["scale"] as? NSNumber
        else { return nil }
        return ViewportMetrics(
            width: CGFloat(width.doubleValue),
            height: CGFloat(height.doubleValue),
            scale: CGFloat(scale.doubleValue)
        )
    }

    private func viewportMatches(
        _ metrics: ViewportMetrics,
        magnification: CGFloat
    ) -> Bool {
        guard let canvasView else { return false }
        let expectedWidth = canvasView.bounds.width / magnification
        let expectedHeight = canvasView.bounds.height / magnification
        let dimensionTolerance = max(1, 1 / magnification)
        let scaleTolerance = max(0.001, magnification * 0.001)
        return abs(metrics.width - expectedWidth) <= dimensionTolerance
            && abs(metrics.height - expectedHeight) <= dimensionTolerance
            && abs(metrics.scale - magnification) <= scaleTolerance
    }

    func synchronizeTransitionViewFrame() {
        guard let transitionView, let canvasView else { return }
        let scale = max(canvasView.window?.backingScaleFactor ?? 1, 1)
        let bounds = canvasView.bounds
        let minX = (bounds.minX * scale).rounded(.down) / scale
        let minY = (bounds.minY * scale).rounded(.down) / scale
        let maxX = (bounds.maxX * scale).rounded(.up) / scale
        let maxY = (bounds.maxY * scale).rounded(.up) / scale
        transitionView.frame = CGRect(
            x: minX,
            y: minY,
            width: maxX - minX,
            height: maxY - minY
        )
    }
}
