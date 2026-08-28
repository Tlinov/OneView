import AppKit
import WebKit

/// Owns the ordered native transaction for one text viewport. The window sizer
/// plans and commits only NSWindow geometry; CodeMirror applies the prepared
/// logical viewport and is the only owner of document scroll offsets. Document
/// replacement checkpoints this transaction, stages the arriving camera under
/// the exact cover, and restores the checkpoint if that candidate is rejected.
@MainActor
final class TextDocumentViewportController {
    typealias PrepareViewportOperation = @MainActor (
        _ webView: TextDocumentWebView,
        _ update: TextDocumentViewportUpdate
    ) async -> Bool

    struct Camera {
        let anchor: CGPoint
        let screenAnchor: CGPoint?
        let resetsCamera: Bool
        let restoredScrollLeft: CGFloat?
        let restoredScrollTop: CGFloat?
        let restoredCameraRemainder: CGPoint?
    }

    struct Request {
        let revision: Int
        let magnification: CGFloat
        let camera: Camera
        let windowScaler: TextDocumentWindowScaler
        let retryCount: Int
    }

    struct PreparedTransaction {
        let request: Request
        let plan: TextDocumentWindowScalePlan?
        let projectedViewportSize: CGSize
        let projectedFrameSize: CGSize?
        let documentMagnification: CGFloat
        let logicalViewport: CGSize
        let update: TextDocumentViewportUpdate
    }

    let input: TextZoomInputController
    let viewportState = TextDocumentViewportState()
    let prepareViewportOperation: PrepareViewportOperation
    var transitionRevision = 0
    var pendingRequest: Request?
    var transitionTask: Task<Void, Never>?
    var managedFrameSize: CGSize?
    var needsFrameReconciliation = false
    var isActive = false
    var isInvalidated = false
    var settlementWaiters: [UUID: TextDocumentViewportSettlementWaiter] = [:]

    var isApplyingZoom: Bool {
        viewportState.isApplyingZoom
    }

    var isSettled: Bool {
        !isActive || transitionTask == nil
            && pendingRequest == nil
            && !viewportState.isApplyingZoom
            && !needsFrameReconciliation
    }

    init(
        lastCommandID: UUID? = nil,
        prepareViewport: @escaping PrepareViewportOperation = { webView, update in
            await webView.prepareViewport(update)
        }
    ) {
        input = TextZoomInputController(lastCommandID: lastCommandID)
        prepareViewportOperation = prepareViewport
    }

    func seedCommandID(_ commandID: UUID?) {
        guard !isInvalidated else { return }
        input.seedCommandID(commandID)
    }

    func invalidate() {
        guard !isInvalidated else { return }
        isInvalidated = true
        isActive = false
        transitionRevision += 1
        transitionTask?.cancel()
        transitionTask = nil
        pendingRequest = nil
        managedFrameSize = nil
        needsFrameReconciliation = false
        viewportState.reset()
        resolveSettlementWaiters(.failure(CancellationError()))
    }

    func prepareDocumentLayout(in webView: TextDocumentWebView) {
        guard !isInvalidated else { return }
        isActive = true
        viewportState.prepare(
            viewportWidth: webView.bounds.width,
            magnification: webView.magnification
        )
        enqueue(
            magnification: webView.magnification,
            camera: Camera(
                anchor: CGPoint(x: 0.5, y: 0.5),
                screenAnchor: nil,
                resetsCamera: transitionRevision == 0,
                restoredScrollLeft: nil,
                restoredScrollTop: transitionRevision == 0 ? 0 : nil,
                restoredCameraRemainder: nil
            ),
            windowScaler: .inert,
            in: webView
        )
    }

    func rebaseDocumentLayoutAfterExternalResize(in webView: TextDocumentWebView) {
        guard isActive, !isInvalidated else { return }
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

    func reconcileFrame(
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
                screenAnchor: nil,
                resetsCamera: false,
                restoredScrollLeft: nil,
                restoredScrollTop: nil,
                restoredCameraRemainder: nil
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
        guard isActive, !isInvalidated else { return }
        guard let command = input.command(for: event) else { return }
        switch command {
        case .fit, .actualSize:
            setMagnification(
                1,
                viewportAnchor: CGPoint(x: 0.5, y: 0.5),
                screenAnchor: nil,
                in: webView,
                windowScaler: windowScaler
            )
        case .zoomIn, .zoomOut:
            guard let factor = command.zoomFactor else { return }
            zoom(
                by: factor,
                viewportAnchor: CGPoint(x: 0.5, y: 0.5),
                screenAnchor: nil,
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
        guard isActive, !isInvalidated else { return }
        let localPoint = event.window == nil
            ? CGPoint(x: webView.bounds.midX, y: webView.bounds.midY)
            : webView.convert(event.locationInWindow, from: nil)
        let anchor = normalized(localPoint, in: viewportBounds(in: webView))
        let screenAnchor = screenPoint(localPoint, in: webView)
        guard let step = input.step(
            phase: event.phase,
            magnification: event.magnification,
            viewportAnchor: anchor,
            screenAnchor: screenAnchor
        ) else { return }
        zoom(
            by: step.factor,
            viewportAnchor: step.viewportAnchor,
            screenAnchor: step.screenAnchor,
            in: webView,
            windowScaler: windowScaler
        )
    }

    private func viewportBounds(in webView: TextDocumentWebView) -> CGRect {
        let insets = webView.safeAreaInsets
        return CGRect(
            x: webView.bounds.minX + insets.left,
            y: webView.bounds.minY + insets.top,
            width: max(1, webView.bounds.width - insets.left - insets.right),
            height: max(1, webView.bounds.height - insets.top - insets.bottom)
        )
    }

    private func normalized(_ point: CGPoint, in bounds: CGRect) -> CGPoint {
        guard bounds.width > 0, bounds.height > 0 else { return CGPoint(x: 0.5, y: 0.5) }
        return CGPoint(
            x: (point.x - bounds.minX) / bounds.width,
            y: (point.y - bounds.minY) / bounds.height
        )
    }

    private func screenPoint(_ point: CGPoint, in webView: TextDocumentWebView) -> CGPoint? {
        guard let window = webView.window else { return nil }
        return window.convertPoint(toScreen: webView.convert(point, to: nil))
    }

    func zoom(
        by factor: CGFloat,
        viewportAnchor: CGPoint = CGPoint(x: 0.5, y: 0.5),
        screenAnchor: CGPoint? = nil,
        in webView: TextDocumentWebView,
        windowScaler: TextDocumentWindowScaler
    ) {
        guard isActive, !isInvalidated else { return }
        viewportState.prepare(
            viewportWidth: webView.bounds.width,
            magnification: webView.magnification
        )
        guard let proposed = viewportState.proposedMagnification(
            currentMagnification: webView.magnification,
            factor: factor
        ) else { return }
        let resolved = windowScaler.resolveMagnification(proposed)
        let intended = viewportState.intendedMagnification(
            fallback: webView.magnification
        )
        guard abs(resolved - intended) > 0.000_001,
              let requested = viewportState.requestMagnification(resolved)
        else { return }
        enqueue(
            magnification: requested,
            camera: Camera(
                anchor: viewportAnchor,
                screenAnchor: screenAnchor,
                resetsCamera: false,
                restoredScrollLeft: nil,
                restoredScrollTop: nil,
                restoredCameraRemainder: nil
            ),
            windowScaler: windowScaler,
            in: webView
        )
    }

    private func setMagnification(
        _ magnification: CGFloat,
        viewportAnchor: CGPoint,
        screenAnchor: CGPoint?,
        in webView: TextDocumentWebView,
        windowScaler: TextDocumentWindowScaler
    ) {
        viewportState.prepare(
            viewportWidth: webView.bounds.width,
            magnification: webView.magnification
        )
        let resolved = windowScaler.resolveMagnification(magnification)
        guard let requested = viewportState.requestMagnification(resolved) else { return }
        enqueue(
            magnification: requested,
            camera: Camera(
                anchor: viewportAnchor,
                screenAnchor: screenAnchor,
                resetsCamera: false,
                restoredScrollLeft: nil,
                restoredScrollTop: nil,
                restoredCameraRemainder: nil
            ),
            windowScaler: windowScaler,
            in: webView
        )
    }
}
