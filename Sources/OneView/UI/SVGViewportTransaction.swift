import AppKit
@preconcurrency import WebKit

/// WebKit and AppKit settle on different compositor clocks. This transaction
/// keeps one exact frame over the live surface until both owners prove the same
/// target, or restores their last committed magnification under that cover.
@MainActor
final class SVGViewportTransaction {
    enum Outcome: Equatable {
        case committed(magnification: CGFloat)
        case rolledBack(magnification: CGFloat)
        case failed(magnification: CGFloat)

        var magnification: CGFloat {
            switch self {
            case let .committed(magnification),
                 let .rolledBack(magnification),
                 let .failed(magnification):
                magnification
            }
        }
    }

    private enum CoverState {
        case transition
        case recovery
    }

    typealias GeometryApplication = @MainActor (CGFloat) -> CGPoint?
    typealias Completion = @MainActor (Outcome) -> Void
    typealias RecoveryRequest = @MainActor (CGFloat) -> Void

    private weak var webView: WKWebView?
    private weak var canvasView: SVGCanvasView?
    private let frameProbe: WebKitFrameProbe
    private let readinessPolicy: SVGReadinessPolicy
    private let recoveryRequest: RecoveryRequest
    private var refinementTask: Task<Void, Never>?
    private var coverView: NSImageView?
    private var coverState: CoverState?
    private var pendingCompletions: [Completion] = []
    private var revision: UInt64 = 0
    private var committedMagnification: CGFloat = 1
    private var hasUncommittedMutation = false
    private var isInvalidated = false

    private(set) var layoutMagnification: CGFloat = 1
    private(set) var lastRefinementUsedBuffer = false

    init(
        webView: WKWebView,
        canvasView: SVGCanvasView,
        frameProbe: WebKitFrameProbe = WebKitFrameProbe(),
        readinessPolicy: SVGReadinessPolicy = .production,
        recoveryRequest: @escaping RecoveryRequest = { _ in }
    ) {
        self.webView = webView
        self.canvasView = canvasView
        self.frameProbe = frameProbe
        self.readinessPolicy = readinessPolicy
        self.recoveryRequest = recoveryRequest
    }

    var needsRefinement: Bool {
        coverView != nil || refinementTask != nil
    }

    var hasTransitionBuffer: Bool {
        coverState == .transition
    }

    var hasRecoveryCover: Bool {
        coverState == .recovery
    }

    func setImmediately(_ magnification: CGFloat, centeredAt point: CGPoint) {
        guard magnification.isFinite, magnification > 0, !isInvalidated else { return }
        revision &+= 1
        refinementTask?.cancel()
        refinementTask = nil
        removeCover()
        committedMagnification = magnification
        layoutMagnification = magnification
        hasUncommittedMutation = false
        lastRefinementUsedBuffer = false
        webView?.setMagnification(magnification, centeredAt: point)
        resolvePending(.committed(magnification: magnification))
    }

    func refine(
        to magnification: CGFloat,
        applyGeometry: @escaping GeometryApplication,
        completion: @escaping Completion
    ) {
        guard magnification.isFinite, magnification > 0, !isInvalidated else {
            completion(.failed(magnification: layoutMagnification))
            return
        }
        pendingCompletions.append(completion)
        revision &+= 1
        let requestRevision = revision
        refinementTask?.cancel()
        if coverView != nil {
            coverState = .transition
            lastRefinementUsedBuffer = true
        } else {
            lastRefinementUsedBuffer = false
        }
        refinementTask = Task { @MainActor [weak self] in
            await self?.performRefinement(
                to: magnification,
                revision: requestRevision,
                applyGeometry: applyGeometry
            )
        }
    }

    func invalidate() {
        guard !isInvalidated else { return }
        isInvalidated = true
        revision &+= 1
        refinementTask?.cancel()
        refinementTask = nil
        removeCover()
        resolvePending(.failed(magnification: layoutMagnification))
    }

    func synchronizeTransitionViewFrame() {
        guard let coverView, let canvasView else { return }
        let scale = max(canvasView.window?.backingScaleFactor ?? 1, 1)
        let bounds = canvasView.bounds
        let minX = (bounds.minX * scale).rounded(.down) / scale
        let minY = (bounds.minY * scale).rounded(.down) / scale
        let maxX = (bounds.maxX * scale).rounded(.up) / scale
        let maxY = (bounds.maxY * scale).rounded(.up) / scale
        coverView.frame = CGRect(
            x: minX,
            y: minY,
            width: maxX - minX,
            height: maxY - minY
        )
    }

    func completeRecovery(
        at magnification: CGFloat,
        centeredAt point: CGPoint
    ) async throws {
        guard !isInvalidated,
              hasRecoveryCover,
              let webView,
              magnification.isFinite,
              magnification > 0
        else { throw PresentationPreparationError.renderingFailed }
        webView.setMagnification(magnification, centeredAt: point)
        try await proveExactFrame(
            magnification: magnification,
            timeout: readinessPolicy.zoomExactFrameTimeout
        )
        guard !isInvalidated else { throw CancellationError() }
        committedMagnification = magnification
        layoutMagnification = magnification
        hasUncommittedMutation = false
        removeCover()
    }
}

private extension SVGViewportTransaction {
    private func performRefinement(
        to magnification: CGFloat,
        revision requestRevision: UInt64,
        applyGeometry: @escaping GeometryApplication
    ) async {
        let signposter = PresentationInstrumentation.signposter
        let interval = signposter.beginInterval(
            "RefineVectorZoom",
            id: signposter.makeSignpostID()
        )
        defer { signposter.endInterval("RefineVectorZoom", interval) }

        guard await prepareTransitionCover(revision: requestRevision) else { return }
        guard isCurrent(requestRevision) else { return }

        guard let webView,
              let canvasView
        else {
            await recoverUncommittedMutationIfNeeded(
                revision: requestRevision,
                applyGeometry: applyGeometry
            )
            return
        }
        layoutMagnification = magnification
        guard let center = applyGeometry(magnification) else {
            await recoverUncommittedMutationIfNeeded(
                revision: requestRevision,
                applyGeometry: applyGeometry
            )
            return
        }
        hasUncommittedMutation = true
        canvasView.layoutSubtreeIfNeeded()
        synchronizeTransitionViewFrame()
        webView.setMagnification(magnification, centeredAt: center)

        do {
            try await proveExactFrame(
                magnification: magnification,
                timeout: readinessPolicy.zoomExactFrameTimeout
            )
            guard isCurrent(requestRevision) else { return }
            committedMagnification = magnification
            layoutMagnification = magnification
            hasUncommittedMutation = false
            removeCover()
            refinementTask = nil
            resolvePending(.committed(magnification: magnification))
        } catch {
            guard isCurrent(requestRevision) else { return }
            await rollback(
                revision: requestRevision,
                applyGeometry: applyGeometry
            )
        }
    }

    private func prepareTransitionCover(revision requestRevision: UInt64) async -> Bool {
        guard coverView == nil else { return true }
        let snapshot: NSImage
        do {
            snapshot = try await captureSnapshot(
                afterScreenUpdates: false,
                timeout: readinessPolicy.transitionSnapshotTimeout
            )
        } catch {
            guard isCurrent(requestRevision) else { return false }
            finishUnchanged()
            return false
        }
        guard isCurrent(requestRevision) else { return false }
        installCover(snapshot)
        guard coverView != nil else {
            finishUnchanged()
            return false
        }
        return true
    }

    private func recoverUncommittedMutationIfNeeded(
        revision requestRevision: UInt64,
        applyGeometry: @escaping GeometryApplication
    ) async {
        if hasUncommittedMutation {
            await rollback(
                revision: requestRevision,
                applyGeometry: applyGeometry
            )
        } else {
            finishUnchanged()
        }
    }

    private func finishUnchanged() {
        let rollbackMagnification = committedMagnification
        layoutMagnification = rollbackMagnification
        removeCover()
        refinementTask = nil
        resolvePending(.rolledBack(magnification: rollbackMagnification))
    }

    private func rollback(
        revision requestRevision: UInt64,
        applyGeometry: @escaping GeometryApplication
    ) async {
        let rollbackMagnification = committedMagnification
        layoutMagnification = rollbackMagnification
        guard let center = applyGeometry(rollbackMagnification),
              let webView,
              let canvasView
        else {
            transferCoverToRecovery()
            refinementTask = nil
            resolvePending(.failed(magnification: rollbackMagnification))
            recoveryRequest(rollbackMagnification)
            return
        }
        canvasView.layoutSubtreeIfNeeded()
        synchronizeTransitionViewFrame()
        webView.setMagnification(rollbackMagnification, centeredAt: center)

        do {
            try await proveExactFrame(
                magnification: rollbackMagnification,
                timeout: readinessPolicy.zoomExactFrameTimeout
            )
            guard isCurrent(requestRevision) else { return }
            layoutMagnification = rollbackMagnification
            hasUncommittedMutation = false
            removeCover()
            refinementTask = nil
            resolvePending(.rolledBack(magnification: rollbackMagnification))
        } catch {
            guard isCurrent(requestRevision) else { return }
            layoutMagnification = rollbackMagnification
            transferCoverToRecovery()
            refinementTask = nil
            resolvePending(.failed(magnification: rollbackMagnification))
            recoveryRequest(rollbackMagnification)
        }
    }

    private func proveExactFrame(
        magnification: CGFloat,
        timeout: Duration
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        guard let webView else { throw PresentationPreparationError.renderingFailed }
        let evidenceTimeout = try remaining(until: deadline, clock: clock)
        async let receipt = frameProbe.animationFrameViewportReceipt(
            in: webView,
            timeout: evidenceTimeout
        )
        async let snapshotProof: Void = proveSnapshot(
            afterScreenUpdates: true,
            timeout: evidenceTimeout
        )
        let metrics = try await receipt
        try await snapshotProof
        guard viewportMatches(metrics, magnification: magnification) else {
            throw PresentationPreparationError.renderingFailed
        }
    }

    private func captureSnapshot(
        afterScreenUpdates: Bool,
        timeout: Duration
    ) async throws -> NSImage {
        guard let webView, webView.bounds.width > 0, webView.bounds.height > 0 else {
            throw PresentationPreparationError.renderingFailed
        }
        let configuration = WKSnapshotConfiguration()
        configuration.rect = webView.bounds
        configuration.afterScreenUpdates = afterScreenUpdates
        return try await frameProbe.snapshot(
            of: webView,
            configuration: configuration,
            timeout: timeout
        )
    }

    private func proveSnapshot(
        afterScreenUpdates: Bool,
        timeout: Duration
    ) async throws {
        _ = try await captureSnapshot(
            afterScreenUpdates: afterScreenUpdates,
            timeout: timeout
        )
    }

    private func viewportMatches(
        _ metrics: WebKitViewportFrameReceipt,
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

    private func remaining(
        until deadline: ContinuousClock.Instant,
        clock: ContinuousClock
    ) throws -> Duration {
        let duration = clock.now.duration(to: deadline)
        guard duration > .zero else { throw PresentationPreparationError.timedOut }
        return duration
    }

    private func installCover(_ image: NSImage) {
        guard coverView == nil, let canvasView, let webView else { return }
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
        coverView = view
        coverState = .transition
        synchronizeTransitionViewFrame()
        lastRefinementUsedBuffer = true
    }

    private func transferCoverToRecovery() {
        coverState = coverView == nil ? nil : .recovery
    }

    private func removeCover() {
        coverView?.removeFromSuperview()
        coverView = nil
        coverState = nil
    }

    private func resolvePending(_ outcome: Outcome) {
        let completions = pendingCompletions
        pendingCompletions.removeAll(keepingCapacity: false)
        completions.forEach { $0(outcome) }
    }

    private func isCurrent(_ requestRevision: UInt64) -> Bool {
        !isInvalidated && revision == requestRevision && !Task.isCancelled
    }
}
