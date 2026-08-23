import AppKit
import WebKit

/// Owns the ordered native transaction for one text viewport. The window sizer
/// plans and commits only NSWindow geometry; CodeMirror applies the prepared
/// logical viewport and is the only owner of document scroll offsets.
@MainActor
final class TextDocumentViewportController {
    private struct Camera {
        let anchor: CGPoint
        let resetsCamera: Bool
        let restoredScrollTop: CGFloat?
    }

    private struct Request {
        let revision: Int
        let magnification: CGFloat
        let camera: Camera
        let windowScaler: TextDocumentWindowScaler
        let retryCount: Int
    }

    private let input: TextZoomInputController
    private let viewportState = TextDocumentViewportState()
    private var transitionRevision = 0
    private var pendingRequest: Request?
    private var transitionTask: Task<Void, Never>?
    private var managedFrameSize: CGSize?
    private var needsFrameReconciliation = false

    var isApplyingZoom: Bool {
        viewportState.isApplyingZoom
    }

    var isSettled: Bool {
        transitionTask == nil
            && pendingRequest == nil
            && !viewportState.isApplyingZoom
            && !needsFrameReconciliation
    }

    init(lastCommandID: UUID? = nil) {
        input = TextZoomInputController(lastCommandID: lastCommandID)
    }

    func seedCommandID(_ commandID: UUID?) {
        input.seedCommandID(commandID)
    }

    func reset(in webView: TextDocumentWebView, restoredScrollTop: CGFloat = 0) {
        input.reset()
        transitionTask?.cancel()
        pendingRequest = nil
        managedFrameSize = nil
        needsFrameReconciliation = false
        viewportState.reset()
        _ = viewportState.prepare(viewportWidth: webView.bounds.width, magnification: 1)
        guard let magnification = viewportState.requestMagnification(1) else { return }
        enqueue(
            magnification: magnification,
            camera: Camera(
                anchor: CGPoint(x: 0.5, y: 0.5),
                resetsCamera: true,
                restoredScrollTop: restoredScrollTop
            ),
            windowScaler: webView.windowScaler,
            in: webView
        )
    }

    func prepareDocumentLayout(in webView: TextDocumentWebView) {
        viewportState.prepare(
            viewportWidth: webView.bounds.width,
            magnification: webView.magnification
        )
        enqueue(
            magnification: webView.magnification,
            camera: Camera(
                anchor: CGPoint(x: 0.5, y: 0.5),
                resetsCamera: transitionRevision == 0,
                restoredScrollTop: transitionRevision == 0 ? 0 : nil
            ),
            windowScaler: .inert,
            in: webView
        )
    }

    func rebaseDocumentLayoutAfterExternalResize(in webView: TextDocumentWebView) {
        if consumesManagedFrame(in: webView) {
            needsFrameReconciliation = false
            return
        }
        if viewportState.isApplyingZoom {
            needsFrameReconciliation = true
            return
        }
        managedFrameSize = nil
        reconcileFrame(in: webView)
    }

    private func reconcileFrame(
        in webView: TextDocumentWebView,
        enqueuesTransaction: Bool = true
    ) {
        viewportState.rebaseAfterExternalResize(
            viewportWidth: webView.bounds.width,
            magnification: webView.magnification
        )
        viewportState.prepare(
            viewportWidth: webView.bounds.width,
            magnification: webView.magnification
        )
        let intendedMagnification = viewportState.intendedMagnification(
            fallback: webView.magnification
        )
        guard enqueuesTransaction else { return }
        enqueue(
            magnification: intendedMagnification,
            camera: Camera(
                anchor: CGPoint(x: 0.5, y: 0.5),
                resetsCamera: false,
                restoredScrollTop: nil
            ),
            windowScaler: .inert,
            in: webView
        )
    }

    func consume(
        _ event: ViewerControls.Event?,
        in webView: TextDocumentWebView,
        windowScaler: TextDocumentWindowScaler
    ) {
        guard let command = input.command(for: event) else { return }
        switch command {
        case .fit, .actualSize:
            setMagnification(
                1,
                viewportAnchor: CGPoint(x: 0.5, y: 0.5),
                in: webView,
                windowScaler: windowScaler
            )
        case .zoomIn, .zoomOut:
            guard let factor = command.zoomFactor else { return }
            zoom(
                by: factor,
                viewportAnchor: CGPoint(x: 0.5, y: 0.5),
                in: webView,
                windowScaler: windowScaler
            )
        }
    }

    func magnify(
        with event: NSEvent,
        in webView: TextDocumentWebView,
        windowScaler: TextDocumentWindowScaler
    ) {
        let localPoint = event.window == nil
            ? CGPoint(x: webView.bounds.midX, y: webView.bounds.midY)
            : webView.convert(event.locationInWindow, from: nil)
        let anchor = normalized(localPoint, in: webView.bounds)
        guard let step = input.step(
            phase: event.phase,
            magnification: event.magnification,
            viewportAnchor: anchor
        ) else { return }
        zoom(
            by: step.factor,
            viewportAnchor: step.viewportAnchor,
            in: webView,
            windowScaler: windowScaler
        )
    }

    func zoom(
        by factor: CGFloat,
        viewportAnchor: CGPoint = CGPoint(x: 0.5, y: 0.5),
        in webView: TextDocumentWebView,
        windowScaler: TextDocumentWindowScaler
    ) {
        viewportState.prepare(
            viewportWidth: webView.bounds.width,
            magnification: webView.magnification
        )
        guard let requested = viewportState.requestZoom(
            currentMagnification: webView.magnification,
            factor: factor
        ) else { return }
        enqueue(
            magnification: requested,
            camera: Camera(
                anchor: viewportAnchor,
                resetsCamera: false,
                restoredScrollTop: nil
            ),
            windowScaler: windowScaler,
            in: webView
        )
    }

    private func setMagnification(
        _ magnification: CGFloat,
        viewportAnchor: CGPoint,
        in webView: TextDocumentWebView,
        windowScaler: TextDocumentWindowScaler
    ) {
        viewportState.prepare(
            viewportWidth: webView.bounds.width,
            magnification: webView.magnification
        )
        guard let requested = viewportState.requestMagnification(magnification) else { return }
        enqueue(
            magnification: requested,
            camera: Camera(
                anchor: viewportAnchor,
                resetsCamera: false,
                restoredScrollTop: nil
            ),
            windowScaler: windowScaler,
            in: webView
        )
    }
}

private extension TextDocumentViewportController {
    private func enqueue(
        magnification: CGFloat,
        camera: Camera,
        windowScaler: TextDocumentWindowScaler,
        retryCount: Int = 0,
        in webView: TextDocumentWebView
    ) {
        transitionRevision += 1
        pendingRequest = Request(
            revision: transitionRevision,
            magnification: magnification,
            camera: Camera(
                anchor: CGPoint(
                    x: min(max(camera.anchor.x, 0), 1),
                    y: min(max(camera.anchor.y, 0), 1)
                ),
                resetsCamera: camera.resetsCamera,
                restoredScrollTop: camera.restoredScrollTop
            ),
            windowScaler: windowScaler,
            retryCount: retryCount
        )
        startDriver(in: webView)
    }

    private func startDriver(in webView: TextDocumentWebView) {
        guard transitionTask == nil else { return }
        transitionTask = Task { @MainActor [weak self, weak webView] in
            guard let self, let webView else { return }
            await drive(in: webView)
            transitionTask = nil
            if pendingRequest != nil {
                startDriver(in: webView)
            }
        }
    }

    private func drive(in webView: TextDocumentWebView) async {
        while !Task.isCancelled, let request = pendingRequest {
            pendingRequest = nil
            guard let pageWidth = viewportState.logicalPageWidth else { continue }

            let plan = request.windowScaler.plan(request.magnification)
            let projectedViewportSize = projectedNativeViewportSize(for: plan, in: webView)
            let projectedFrameSize = projectedWebViewFrameSize(for: plan, in: webView)
            let documentMagnification = plan?.documentMagnification
                ?? request.magnification
            let logicalViewport = CGSize(
                width: projectedViewportSize.width / max(documentMagnification, 0.01),
                height: projectedViewportSize.height / max(documentMagnification, 0.01)
            )
            let update = TextDocumentViewportUpdate(
                revision: request.revision,
                pageWidth: pageWidth,
                viewportSize: logicalViewport,
                anchor: request.camera.anchor,
                resetsCamera: request.camera.resetsCamera,
                restoredScrollTop: request.camera.restoredScrollTop
            )
            guard await webView.prepareViewport(update) else { continue }
            guard !Task.isCancelled, request.revision == transitionRevision else { continue }

            viewportState.beginApplyingZoom()
            defer { finishApplyingViewport(in: webView) }
            managedFrameSize = projectedFrameSize
            let committedScale = plan.flatMap(request.windowScaler.commit)
            if plan != nil, committedScale == nil {
                managedFrameSize = nil
                retry(request, in: webView)
                continue
            }
            webView.window?.contentView?.layoutSubtreeIfNeeded()
            let appliedMagnification = committedScale?.documentMagnification
                ?? documentMagnification
            if abs(webView.magnification - appliedMagnification) > 0.000_001 {
                webView.magnification = appliedMagnification
            }

            let committedViewport = await webView.commitViewport(revision: request.revision)
            guard !Task.isCancelled, request.revision == transitionRevision else { continue }
            if committedViewport.map({ viewportMatches($0, expected: logicalViewport) }) != true {
                retry(request, in: webView)
            }
        }
    }

    private func retry(_ request: Request, in webView: TextDocumentWebView) {
        guard request.retryCount == 0, request.revision == transitionRevision else { return }
        enqueue(
            magnification: request.magnification,
            camera: request.camera,
            windowScaler: request.windowScaler,
            retryCount: 1,
            in: webView
        )
    }

    private func finishApplyingViewport(in webView: TextDocumentWebView) {
        viewportState.endApplyingZoom()
        guard needsFrameReconciliation else { return }
        needsFrameReconciliation = false
        if consumesManagedFrame(in: webView) { return }
        managedFrameSize = nil
        reconcileFrame(in: webView, enqueuesTransaction: pendingRequest == nil)
    }

    private func consumesManagedFrame(in webView: TextDocumentWebView) -> Bool {
        guard let managedFrameSize else { return false }
        let tolerance = 0.5 / max(webView.window?.backingScaleFactor ?? 1, 1)
        let widthMatches = abs(webView.bounds.width - managedFrameSize.width) <= tolerance
        let heightMatches = abs(webView.bounds.height - managedFrameSize.height) <= tolerance
        guard widthMatches, heightMatches else { return false }
        self.managedFrameSize = nil
        return true
    }

    private func normalized(_ point: CGPoint, in bounds: CGRect) -> CGPoint {
        guard bounds.width > 0, bounds.height > 0 else { return CGPoint(x: 0.5, y: 0.5) }
        return CGPoint(
            x: (point.x - bounds.minX) / bounds.width,
            y: (point.y - bounds.minY) / bounds.height
        )
    }

    private func projectedNativeViewportSize(
        for plan: TextDocumentWindowScalePlan?,
        in webView: TextDocumentWebView
    ) -> CGSize {
        let insets = webView.safeAreaInsets
        let currentSize = CGSize(
            width: max(1, webView.bounds.width - insets.left - insets.right),
            height: max(1, webView.bounds.height - insets.top - insets.bottom)
        )
        guard let plan, let window = webView.window else { return currentSize }
        let sourceContentSize = window.contentRect(forFrameRect: plan.sourceFrame).size
        return CGSize(
            width: max(1, currentSize.width + plan.contentSize.width - sourceContentSize.width),
            height: max(1, currentSize.height + plan.contentSize.height - sourceContentSize.height)
        )
    }

    private func projectedWebViewFrameSize(
        for plan: TextDocumentWindowScalePlan?,
        in webView: TextDocumentWebView
    ) -> CGSize? {
        guard let plan, plan.targetFrame != plan.sourceFrame,
              let window = webView.window
        else { return nil }
        let sourceContentSize = window.contentRect(forFrameRect: plan.sourceFrame).size
        return CGSize(
            width: max(1, webView.bounds.width + plan.contentSize.width - sourceContentSize.width),
            height: max(1, webView.bounds.height + plan.contentSize.height - sourceContentSize.height)
        )
    }

    private func viewportMatches(
        _ viewport: TextDocumentViewportSnapshot,
        expected: CGSize
    ) -> Bool {
        abs(viewport.editorViewportSize.width - expected.width) <= 1
            && abs(viewport.editorViewportSize.height - expected.height) <= 1
    }
}
