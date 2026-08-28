import AppKit

@MainActor
final class TextDocumentViewportSettlementWaiter {
    let continuation: CheckedContinuation<Void, Error>
    var timeoutTask: Task<Void, Never>?

    init(continuation: CheckedContinuation<Void, Error>) {
        self.continuation = continuation
    }
}

extension TextDocumentViewportController {
    func captureCheckpoint(
        in webView: TextDocumentWebView,
        deadline: PresentationReadinessDeadline
    ) async throws -> TextDocumentViewportCheckpoint {
        try await waitForSettlement(timeout: deadline.remaining())
        try Task.checkCancellation()
        guard isActive, !isInvalidated,
              let timeout = try? deadline.remaining(),
              let renderer = await bridge.capture(webView, timeout)
        else { throw PresentationPreparationError.renderingFailed }
        let checkpoint = TextDocumentViewportCheckpoint(
            renderer: renderer,
            controller: viewportState.checkpoint()
        )
        try deadline.check()
        return checkpoint
    }

    func stageDocument(
        in webView: TextDocumentWebView,
        restoredScrollTop: CGFloat,
        deadline: PresentationReadinessDeadline
    ) async throws {
        try await waitForSettlement(timeout: deadline.remaining())
        try Task.checkCancellation()
        guard isActive, !isInvalidated else {
            throw PresentationPreparationError.renderingFailed
        }
        input.reset()
        transitionTask?.cancel()
        pendingRequest = nil
        managedFrameSize = nil
        needsFrameReconciliation = false
        viewportState.reset()
        viewportState.prepare(windowMagnification: 1)
        guard let magnification = viewportState.requestWindowMagnification(1) else {
            throw PresentationPreparationError.renderingFailed
        }
        try enqueue(
            windowMagnification: magnification,
            camera: Camera(
                resetsCamera: true,
                restoredScrollLeft: nil,
                restoredScrollTop: restoredScrollTop,
                restoredCameraRemainder: nil
            ),
            windowScaler: webView.windowScaler,
            deadlines: timingPolicy.deadlines(
                using: readinessClock,
                boundedBy: deadline
            ),
            in: webView
        )
        try await waitForSettlement(timeout: deadline.remaining())
        try await validateDocumentCamera(
            in: webView,
            magnification: 1,
            deadline: deadline
        )
        try deadline.check()
    }

    func restoreDocument(
        _ checkpoint: TextDocumentViewportCheckpoint,
        in webView: TextDocumentWebView,
        deadline: PresentationReadinessDeadline
    ) async throws {
        try await waitForSettlement(timeout: deadline.remaining())
        try Task.checkCancellation()
        guard isActive, !isInvalidated else {
            throw PresentationPreparationError.renderingFailed
        }
        input.reset()
        transitionTask?.cancel()
        pendingRequest = nil
        managedFrameSize = nil
        needsFrameReconciliation = false
        viewportState.restore(checkpoint.controller)
        viewportState.prepare(windowMagnification: 1)
        let restoredMagnification = viewportState.intendedWindowMagnification(fallback: 1)
        guard let magnification = viewportState.requestWindowMagnification(restoredMagnification) else {
            throw PresentationPreparationError.renderingFailed
        }
        try enqueue(
            windowMagnification: magnification,
            camera: Camera(
                resetsCamera: true,
                restoredScrollLeft: checkpoint.renderer.scrollOffset.x,
                restoredScrollTop: checkpoint.renderer.scrollOffset.y,
                restoredCameraRemainder: checkpoint.renderer.cameraRemainder
            ),
            windowScaler: webView.windowScaler,
            deadlines: timingPolicy.deadlines(
                using: readinessClock,
                boundedBy: deadline
            ),
            in: webView
        )
        try await waitForSettlement(timeout: deadline.remaining())
        try await validateDocumentCamera(
            in: webView,
            magnification: 1,
            checkpoint: checkpoint.renderer,
            deadline: deadline
        )
        try deadline.check()
    }

    private func waitForSettlement(timeout: Duration) async throws {
        try Task.checkCancellation()
        if isSettled { return }
        let waiterID = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if isSettled {
                    continuation.resume()
                    return
                }
                let waiter = TextDocumentViewportSettlementWaiter(continuation: continuation)
                settlementWaiters[waiterID] = waiter
                waiter.timeoutTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: max(timeout, .zero))
                    guard !Task.isCancelled else { return }
                    self?.resolveSettlementWaiter(
                        waiterID,
                        .failure(PresentationPreparationError.timedOut)
                    )
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.resolveSettlementWaiter(waiterID, .failure(CancellationError()))
            }
        }
    }

    func resolveSettlementWaitersIfSettled() {
        guard isSettled else { return }
        resolveSettlementWaiters(.success(()))
    }

    func resolveSettlementWaiters(_ result: Result<Void, Error>) {
        let waiters = settlementWaiters
        settlementWaiters.removeAll()
        for waiter in waiters.values {
            waiter.timeoutTask?.cancel()
            waiter.continuation.resume(with: result)
        }
    }

    private func resolveSettlementWaiter(
        _ waiterID: UUID,
        _ result: Result<Void, Error>
    ) {
        guard let waiter = settlementWaiters.removeValue(forKey: waiterID) else { return }
        waiter.timeoutTask?.cancel()
        waiter.continuation.resume(with: result)
    }

    private func validateDocumentCamera(
        in webView: TextDocumentWebView,
        magnification: CGFloat,
        checkpoint: TextDocumentViewportSnapshot? = nil,
        deadline: PresentationReadinessDeadline
    ) async throws {
        let timeout = try deadline.remaining()
        guard abs(webView.magnification - magnification) < 0.000_01,
              let viewport = await bridge.capture(webView, timeout),
              abs(viewport.cameraRemainder.x) < 1,
              abs(viewport.cameraRemainder.y) < 1
        else { throw PresentationPreparationError.renderingFailed }
        guard let checkpoint else { return }
        guard abs(viewport.scrollOffset.x - checkpoint.scrollOffset.x) <= 1,
              abs(viewport.scrollOffset.y - checkpoint.scrollOffset.y) <= 1,
              abs(viewport.cameraRemainder.x - checkpoint.cameraRemainder.x) < 1,
              abs(viewport.cameraRemainder.y - checkpoint.cameraRemainder.y) < 1
        else { throw PresentationPreparationError.renderingFailed }
    }
}
