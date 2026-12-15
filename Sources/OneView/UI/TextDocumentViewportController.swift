import AppKit
import WebKit

@MainActor
struct TextDocumentViewportTimingPolicy {
    let forwardTimeout: Duration
    let recoveryTimeout: Duration

    static let production = Self(
        forwardTimeout: .milliseconds(2250),
        recoveryTimeout: .milliseconds(750)
    )

    func deadlines(using clock: PresentationReadinessClock) -> TextDocumentViewportDeadlines {
        TextDocumentViewportDeadlines(
            forward: clock.deadline(after: forwardTimeout),
            terminal: clock.deadline(after: forwardTimeout + recoveryTimeout)
        )
    }

    func deadlines(
        using clock: PresentationReadinessClock,
        boundedBy terminalDeadline: PresentationReadinessDeadline
    ) throws -> TextDocumentViewportDeadlines {
        let remaining = try terminalDeadline.remaining()
        let reservedRecovery = min(
            recoveryTimeout,
            max(remaining - .milliseconds(1), .zero)
        )
        return TextDocumentViewportDeadlines(
            forward: clock.deadline(
                after: min(forwardTimeout, max(remaining - reservedRecovery, .zero))
            ),
            terminal: terminalDeadline
        )
    }
}

struct TextDocumentViewportDeadlines {
    let forward: PresentationReadinessDeadline
    let terminal: PresentationReadinessDeadline
}

@MainActor
struct TextDocumentViewportBridge {
    typealias Prepare = @MainActor (
        TextDocumentWebView,
        TextDocumentViewportUpdate,
        Duration
    ) async -> TextDocumentViewportSnapshot?
    typealias Commit = @MainActor (
        TextDocumentWebView,
        Int,
        Duration
    ) async -> TextDocumentViewportSnapshot?
    typealias Capture = @MainActor (
        TextDocumentWebView,
        Duration
    ) async -> TextDocumentViewportSnapshot?

    let prepare: Prepare
    let commit: Commit
    let capture: Capture

    static func live(frameProbe: WebKitFrameProbe = WebKitFrameProbe()) -> Self {
        Self(
            prepare: { webView, update, timeout in
                await webView.prepareViewport(update, frameProbe: frameProbe, timeout: timeout)
            },
            commit: { webView, revision, timeout in
                await webView.commitViewport(
                    revision: revision,
                    frameProbe: frameProbe,
                    timeout: timeout
                )
            },
            capture: { webView, timeout in
                await webView.captureViewport(frameProbe: frameProbe, timeout: timeout)
            }
        )
    }
}

/// Owns the ordered native transaction for one text viewport. The window sizer
/// plans and commits only NSWindow geometry; CodeMirror applies the prepared
/// logical viewport and is the only owner of document scroll offsets. Document
/// replacement checkpoints this transaction, stages the arriving camera under
/// the exact cover, and restores the checkpoint if that candidate is rejected.
@MainActor
final class TextDocumentViewportController {
    struct Camera {
        let resetsCamera: Bool
        let restoredScrollLeft: CGFloat?
        let restoredScrollTop: CGFloat?
        let restoredCameraRemainder: CGPoint?
    }

    struct Request {
        let revision: Int
        let windowMagnification: CGFloat
        let camera: Camera
        let windowScaler: TextDocumentWindowScaler
        let retryCount: Int
        let deadlines: TextDocumentViewportDeadlines
    }

    struct PreparedTransaction {
        let request: Request
        let plan: ViewerWindowZoomPlan?
        let projectedViewportSize: CGSize
        let projectedFrameSize: CGSize?
        let logicalViewport: CGSize
        let update: TextDocumentViewportUpdate
        let baselineViewport: TextDocumentViewportSnapshot
        let baselineWindowMagnification: CGFloat
        let sourceWebViewFrameSize: CGSize
    }

    let input: TextZoomInputController
    let viewportState = TextDocumentViewportState()
    let bridge: TextDocumentViewportBridge
    let timingPolicy: TextDocumentViewportTimingPolicy
    let readinessClock: PresentationReadinessClock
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
        bridge: TextDocumentViewportBridge = .live(),
        timingPolicy: TextDocumentViewportTimingPolicy = .production,
        readinessClock: PresentationReadinessClock = .continuous
    ) {
        input = TextZoomInputController(lastCommandID: lastCommandID)
        self.bridge = bridge
        self.timingPolicy = timingPolicy
        self.readinessClock = readinessClock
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

    func failTerminally(_ error: Error, in webView: TextDocumentWebView) {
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
        resolveSettlementWaiters(.failure(error))
        webView.reportDocumentViewportFailure(error)
    }

    func prepareDocumentLayout(in webView: TextDocumentWebView) {
        guard !isInvalidated else { return }
        isActive = true
        viewportState.prepare(windowMagnification: 1)
        enqueue(
            windowMagnification: 1,
            camera: Camera(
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
        viewportState.rebaseAfterExternalResize()
        viewportState.prepare(windowMagnification: 1)
        let intendedMagnification = viewportState.intendedWindowMagnification(fallback: 1)
        guard enqueuesTransaction else { return }
        enqueue(
            windowMagnification: intendedMagnification,
            camera: Camera(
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
            setWindowMagnification(
                1,
                in: webView,
                windowScaler: windowScaler
            )
        case .zoomIn, .zoomOut:
            guard let factor = command.zoomFactor else { return }
            zoom(
                by: factor,
                in: webView,
                windowScaler: windowScaler
            )
        case .rotateLeft, .rotateRight:
            break
        }
    }

    func magnify(
        with event: NSEvent,
        in webView: TextDocumentWebView,
        windowScaler: TextDocumentWindowScaler
    ) {
        guard isActive, !isInvalidated else { return }
        guard let step = input.step(
            phase: event.phase,
            magnification: event.magnification
        ) else { return }
        zoom(
            by: step.factor,
            in: webView,
            windowScaler: windowScaler
        )
    }

    func zoom(
        by factor: CGFloat,
        in webView: TextDocumentWebView,
        windowScaler: TextDocumentWindowScaler
    ) {
        guard isActive, !isInvalidated else { return }
        viewportState.prepare(windowMagnification: 1)
        guard let proposed = viewportState.proposedWindowMagnification(
            currentWindowMagnification: 1,
            factor: factor
        ), let resolved = windowScaler.resolveMagnification(proposed)
        else { return }
        let intended = viewportState.intendedWindowMagnification(fallback: 1)
        guard abs(resolved - intended) > 0.000_001,
              let requested = viewportState.requestWindowMagnification(resolved)
        else { return }
        enqueue(
            windowMagnification: requested,
            camera: Camera(
                resetsCamera: false,
                restoredScrollLeft: nil,
                restoredScrollTop: nil,
                restoredCameraRemainder: nil
            ),
            windowScaler: windowScaler,
            in: webView
        )
    }

    private func setWindowMagnification(
        _ magnification: CGFloat,
        in webView: TextDocumentWebView,
        windowScaler: TextDocumentWindowScaler
    ) {
        viewportState.prepare(windowMagnification: 1)
        guard let resolved = windowScaler.resolveMagnification(magnification),
              let requested = viewportState.requestWindowMagnification(resolved)
        else { return }
        enqueue(
            windowMagnification: requested,
            camera: Camera(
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
