import AppKit
@preconcurrency import WebKit

/// Owns the WebKit half of SVG zoom. AppKit owns window, canvas, and camera
/// geometry; this controller applies the same target directly to WebKit and
/// proves the final vector frame without putting a bitmap in the success path.
@MainActor
final class SVGViewportController {
    enum Phase: Equatable {
        case preparing
        case stable
        case interacting
        case settling
        case recovering
    }

    typealias RecoveryRequest = @MainActor () -> Void

    private struct PendingMagnificationStep {
        var factor: CGFloat
        var anchor: ImageCanvasMagnificationAnchor
        var perform: ImageCanvasMagnificationStep
    }

    private weak var webView: WKWebView?
    private weak var canvasView: SVGCanvasView?
    private let frameProbe: WebKitFrameProbe
    private let readinessPolicy: SVGReadinessPolicy
    private let readinessClock: PresentationReadinessClock
    private let recoveryRequest: RecoveryRequest
    private var settlementTask: Task<Void, Never>?
    private var liveStepTask: Task<Void, Never>?
    private var pendingMagnificationStep: PendingMagnificationStep?
    private var liveStepIsInFlight = false
    private var isPerformingLiveStep = false
    private var liveStepAppliedWebKitTarget = false
    private var shouldSettleAfterLiveSteps = false
    private var recoveryImage: NSImage?
    private var recoveryCoverView: NSImageView?
    private var revision: UInt64 = 0
    private var isInvalidated = false

    private(set) var phase: Phase = .preparing
    private(set) var intendedMagnification: CGFloat = 1
    private(set) var committedMagnification: CGFloat = 1
    private(set) var liveStepReceiptCount = 0
    private(set) var liveStepProbeCount = 0
    private(set) var liveStepViewportMismatchCount = 0
    private(set) var coalescedMagnificationRequestCount = 0

    init(
        webView: WKWebView,
        canvasView: SVGCanvasView,
        frameProbe: WebKitFrameProbe = WebKitFrameProbe(),
        readinessPolicy: SVGReadinessPolicy = .production,
        readinessClock: PresentationReadinessClock = .continuous,
        recoveryRequest: @escaping RecoveryRequest = {}
    ) {
        self.webView = webView
        self.canvasView = canvasView
        self.frameProbe = frameProbe
        self.readinessPolicy = readinessPolicy
        self.readinessClock = readinessClock
        self.recoveryRequest = recoveryRequest
    }

    var hasRecoveryCover: Bool {
        recoveryCoverView != nil
    }

    func commitInitialFrame(_ image: NSImage, magnification: CGFloat) {
        guard !isInvalidated, phase != .recovering,
              magnification.isFinite, magnification > 0
        else { return }
        intendedMagnification = magnification
        committedMagnification = magnification
        recoveryImage = SVGRecoveryImage.bounded(image)
        phase = .stable
    }

    func beginMagnification() {
        guard !isInvalidated else { return }
        let interruptedSettlement = settlementTask != nil
        settlementTask?.cancel()
        settlementTask = nil
        if interruptedSettlement {
            revision &+= 1
        }
        shouldSettleAfterLiveSteps = false
        if phase != .preparing, phase != .recovering {
            phase = .interacting
        }
    }

    func scheduleMagnificationStep(
        factor: CGFloat,
        anchor: ImageCanvasMagnificationAnchor,
        perform: @escaping ImageCanvasMagnificationStep
    ) {
        guard factor.isFinite, factor > 0, !isInvalidated, phase != .recovering else {
            return
        }
        let request = PendingMagnificationStep(
            factor: factor,
            anchor: anchor,
            perform: perform
        )
        // Before the first committed frame, fitting and even an early user
        // gesture still belong to presentation preparation. Apply their
        // geometry synchronously, but do not start a live-frame receipt or
        // recovery load against the WebView that preparation already owns.
        if phase == .preparing {
            isPerformingLiveStep = true
            liveStepAppliedWebKitTarget = false
            request.perform(request.factor, request.anchor)
            isPerformingLiveStep = false
            liveStepAppliedWebKitTarget = false
            return
        }
        guard liveStepIsInFlight || isPerformingLiveStep else {
            performLiveStep(request)
            return
        }
        coalescedMagnificationRequestCount += 1
        if var pendingMagnificationStep {
            pendingMagnificationStep.factor = min(
                max(pendingMagnificationStep.factor * factor, 0.1),
                10
            )
            pendingMagnificationStep.anchor = anchor
            pendingMagnificationStep.perform = perform
            self.pendingMagnificationStep = pendingMagnificationStep
        } else {
            pendingMagnificationStep = request
        }
    }

    func apply(_ magnification: CGFloat, centeredAt _: CGPoint) {
        guard magnification.isFinite, magnification > 0, !isInvalidated else { return }
        if !isPerformingLiveStep {
            cancelLiveStep()
        }
        intendedMagnification = magnification
        revision &+= 1
        settlementTask?.cancel()
        settlementTask = nil
        guard phase != .recovering, let webView else { return }
        // The outer canvas is the camera owner. Giving the same anchor to
        // WebKit would create a second, independently rounded scroll owner.
        webView.setMagnification(magnification, centeredAt: .zero)
        if isPerformingLiveStep {
            liveStepAppliedWebKitTarget = true
        }
    }

    func endMagnification() {
        guard !isInvalidated, phase != .preparing, phase != .recovering else { return }
        shouldSettleAfterLiveSteps = true
        guard !liveStepIsInFlight, pendingMagnificationStep == nil else {
            phase = .interacting
            return
        }
        startSettlement()
    }

    func beginExternalRecovery() {
        guard !isInvalidated else { return }
        revision &+= 1
        cancelLiveStep()
        settlementTask?.cancel()
        settlementTask = nil
        phase = .recovering
        installRecoveryCover()
    }

    func completeRecovery(centeredAt _: CGPoint) async throws {
        guard !isInvalidated, phase == .recovering, let webView else {
            throw PresentationPreparationError.renderingFailed
        }
        let deadline = readinessPolicy.rollbackDeadline(using: readinessClock)
        while true {
            try Task.checkCancellation()
            let requestRevision = revision
            let target = intendedMagnification
            webView.setMagnification(target, centeredAt: .zero)
            let snapshot: NSImage
            do {
                snapshot = try await proveExactFrame(
                    magnification: target,
                    deadline: deadline
                )
            } catch {
                guard requestRevision == revision else { continue }
                throw error
            }
            guard !isInvalidated else { throw CancellationError() }
            guard requestRevision == revision else { continue }
            committedMagnification = target
            recoveryImage = SVGRecoveryImage.bounded(snapshot)
            phase = .stable
            settlementTask = nil
            removeRecoveryCover()
            return
        }
    }

    func synchronizeRecoveryCoverFrame() {
        guard let recoveryCoverView, let canvasView else { return }
        let visibleRect = canvasView.visibleRect
        recoveryCoverView.frame = visibleRect.isEmpty ? canvasView.bounds : visibleRect
    }

    func invalidate() {
        guard !isInvalidated else { return }
        isInvalidated = true
        revision &+= 1
        cancelLiveStep()
        settlementTask?.cancel()
        settlementTask = nil
        recoveryImage = nil
        removeRecoveryCover()
    }
}

private extension SVGViewportController {
    private func performLiveStep(_ request: PendingMagnificationStep) {
        guard !isInvalidated, phase != .preparing, phase != .recovering else { return }
        liveStepIsInFlight = true
        isPerformingLiveStep = true
        liveStepAppliedWebKitTarget = false
        phase = .interacting
        request.perform(request.factor, request.anchor)
        isPerformingLiveStep = false

        guard liveStepAppliedWebKitTarget else {
            finishLiveStep()
            return
        }
        let target = intendedMagnification
        let requestRevision = revision
        liveStepTask?.cancel()
        liveStepTask = Task { @MainActor [weak self] in
            await self?.proveLiveStep(
                magnification: target,
                revision: requestRevision
            )
        }
    }

    func proveLiveStep(magnification: CGFloat, revision requestRevision: UInt64) async {
        guard let webView else {
            failLiveStep(revision: requestRevision)
            return
        }
        let deadline = readinessPolicy.zoomDeadline(using: readinessClock)
        do {
            while true {
                let receipt = try await frameProbe.animationFrameViewportReceipt(
                    in: webView,
                    timeout: deadline.remaining()
                )
                try deadline.check()
                guard isCurrent(requestRevision) else { return }
                liveStepProbeCount += 1
                if viewportMatches(receipt, magnification: magnification) {
                    committedMagnification = magnification
                    liveStepReceiptCount += 1
                    finishLiveStep()
                    return
                }
                liveStepViewportMismatchCount += 1
            }
        } catch {
            failLiveStep(revision: requestRevision)
        }
    }

    func finishLiveStep() {
        liveStepTask = nil
        liveStepIsInFlight = false
        liveStepAppliedWebKitTarget = false
        if let next = pendingMagnificationStep {
            pendingMagnificationStep = nil
            if abs(next.factor - 1) >= 0.000_001 {
                performLiveStep(next)
                return
            }
        }
        if shouldSettleAfterLiveSteps {
            startSettlement()
        } else if phase != .recovering {
            phase = .interacting
        }
    }

    func failLiveStep(revision requestRevision: UInt64) {
        guard isCurrent(requestRevision) else { return }
        liveStepTask = nil
        liveStepIsInFlight = false
        pendingMagnificationStep = nil
        liveStepAppliedWebKitTarget = false
        shouldSettleAfterLiveSteps = false
        phase = .recovering
        installRecoveryCover()
        recoveryRequest()
    }

    func cancelLiveStep() {
        liveStepTask?.cancel()
        liveStepTask = nil
        liveStepIsInFlight = false
        isPerformingLiveStep = false
        liveStepAppliedWebKitTarget = false
        pendingMagnificationStep = nil
        shouldSettleAfterLiveSteps = false
    }

    func startSettlement() {
        guard !isInvalidated, phase != .preparing, phase != .recovering else { return }
        shouldSettleAfterLiveSteps = false
        revision &+= 1
        let requestRevision = revision
        let target = intendedMagnification
        phase = .settling
        settlementTask?.cancel()
        settlementTask = Task { @MainActor [weak self] in
            await self?.settle(to: target, revision: requestRevision)
        }
    }

    func settle(to magnification: CGFloat, revision requestRevision: UInt64) async {
        let deadline = readinessPolicy.zoomDeadline(using: readinessClock)
        do {
            let snapshot = try await proveExactFrame(
                magnification: magnification,
                deadline: deadline
            )
            guard isCurrent(requestRevision) else { return }
            committedMagnification = magnification
            recoveryImage = SVGRecoveryImage.bounded(snapshot)
            phase = .stable
            settlementTask = nil
        } catch {
            guard isCurrent(requestRevision) else { return }
            phase = .recovering
            settlementTask = nil
            installRecoveryCover()
            recoveryRequest()
        }
    }

    func proveExactFrame(
        magnification: CGFloat,
        deadline: PresentationReadinessDeadline
    ) async throws -> NSImage {
        guard let webView else { throw PresentationPreparationError.renderingFailed }
        let receiptTimeout = try deadline.remaining()
        async let receipt = frameProbe.animationFrameViewportReceipt(
            in: webView,
            timeout: receiptTimeout
        )
        let snapshot = try await captureVisibleSnapshot(deadline: deadline)
        let metrics = try await receipt
        try deadline.check()
        guard viewportMatches(metrics, magnification: magnification) else {
            throw PresentationPreparationError.renderingFailed
        }
        return snapshot
    }

    func captureVisibleSnapshot(
        deadline: PresentationReadinessDeadline
    ) async throws -> NSImage {
        guard let webView, let canvasView,
              webView.bounds.width > 0, webView.bounds.height > 0
        else { throw PresentationPreparationError.renderingFailed }
        let visibleCanvasRect = canvasView.visibleRect.isEmpty
            ? canvasView.bounds
            : canvasView.visibleRect
        var snapshotRect = webView.convert(visibleCanvasRect, from: canvasView)
            .intersection(webView.bounds)
        if snapshotRect.isEmpty {
            snapshotRect = webView.bounds
        }
        let configuration = WKSnapshotConfiguration()
        configuration.rect = snapshotRect
        configuration.afterScreenUpdates = true
        let image = try await frameProbe.snapshot(
            of: webView,
            configuration: configuration,
            timeout: deadline.remaining()
        )
        try deadline.check()
        return image
    }

    func viewportMatches(
        _ metrics: WebKitViewportFrameReceipt,
        magnification: CGFloat
    ) -> Bool {
        guard let webView else { return false }
        let backingScale = max(webView.window?.backingScaleFactor ?? 1, 1)
        let dimensionTolerance = 1 + 1 / backingScale
        let renderedWidth = metrics.width * magnification
        let renderedHeight = metrics.height * magnification
        let scaleTolerance = max(0.001, magnification * 0.001)
        return abs(renderedWidth - webView.bounds.width) <= dimensionTolerance
            && abs(renderedHeight - webView.bounds.height) <= dimensionTolerance
            && abs(webView.magnification - magnification) <= scaleTolerance
    }

    func installRecoveryCover() {
        guard recoveryCoverView == nil,
              let recoveryImage, let canvasView, let webView
        else { return }
        let view = NSImageView(frame: .zero)
        view.image = recoveryImage
        view.imageScaling = .scaleNone
        view.imageAlignment = .alignCenter
        view.animates = false
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.clear.cgColor
        canvasView.addSubview(view, positioned: .above, relativeTo: webView)
        recoveryCoverView = view
        synchronizeRecoveryCoverFrame()
        canvasView.magnificationRecoveryCoverDidChange()
    }

    func removeRecoveryCover() {
        let hadCover = recoveryCoverView != nil
        recoveryCoverView?.removeFromSuperview()
        recoveryCoverView = nil
        if hadCover {
            canvasView?.magnificationRecoveryCoverDidChange()
        }
    }

    func isCurrent(_ requestRevision: UInt64) -> Bool {
        requestRevision == revision && !isInvalidated && !Task.isCancelled
    }
}
