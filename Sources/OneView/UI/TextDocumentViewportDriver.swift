import AppKit

extension TextDocumentViewportController {
    func enqueue(
        windowMagnification: CGFloat,
        camera: Camera,
        windowScaler: TextDocumentWindowScaler,
        retryCount: Int = 0,
        deadlines: TextDocumentViewportDeadlines? = nil,
        in webView: TextDocumentWebView
    ) {
        guard isActive, !isInvalidated else { return }
        let deadlines = deadlines ?? timingPolicy.deadlines(using: readinessClock)
        transitionRevision += 1
        pendingRequest = Request(
            revision: transitionRevision,
            windowMagnification: windowMagnification,
            camera: camera,
            windowScaler: windowScaler,
            retryCount: retryCount,
            deadlines: deadlines
        )
        startDriver(in: webView)
    }

    private func startDriver(in webView: TextDocumentWebView) {
        guard !isInvalidated, transitionTask == nil else { return }
        transitionTask = Task { @MainActor [weak self, weak webView] in
            guard let self, let webView else { return }
            await drive(in: webView)
            transitionTask = nil
            if !isInvalidated, pendingRequest != nil {
                startDriver(in: webView)
            }
            resolveSettlementWaitersIfSettled()
        }
    }

    private func drive(in webView: TextDocumentWebView) async {
        while !Task.isCancelled, let request = pendingRequest {
            pendingRequest = nil
            guard let transaction = await prepare(request, in: webView) else { continue }
            await commit(transaction, in: webView)
        }
    }

    private func prepare(
        _ request: Request,
        in webView: TextDocumentWebView
    ) async -> PreparedTransaction? {
        guard !isInvalidated, !Task.isCancelled else { return nil }
        let plan = request.windowScaler.plan(request.windowMagnification)
        let projectedViewportSize = projectedNativeViewportSize(for: plan, in: webView)
        let logicalViewport = projectedViewportSize
        let update = viewportUpdate(
            for: request,
            pageWidth: logicalViewport.width,
            logicalViewport: logicalViewport
        )
        guard let timeout = try? request.deadlines.forward.remaining(),
              let baselineViewport = await bridge.prepare(webView, update, timeout)
        else {
            retryBeforeNativeMutation(request, in: webView)
            return nil
        }
        guard isCurrent(request) else { return nil }
        return PreparedTransaction(
            request: request,
            plan: plan,
            projectedViewportSize: projectedViewportSize,
            projectedFrameSize: projectedWebViewFrameSize(for: plan, in: webView),
            logicalViewport: logicalViewport,
            update: update,
            baselineViewport: baselineViewport,
            baselineWindowMagnification: viewportState.lastAcceptedWindowMagnification(fallback: 1),
            sourceWebViewFrameSize: webView.bounds.size
        )
    }

    private func commit(
        _ transaction: PreparedTransaction,
        in webView: TextDocumentWebView
    ) async {
        let request = transaction.request
        viewportState.beginApplyingZoom()
        defer { finishApplyingViewport(in: webView) }
        managedFrameSize = transaction.projectedFrameSize
        let committedScale = transaction.plan.flatMap(request.windowScaler.commit)
        guard transaction.plan == nil || committedScale != nil else {
            managedFrameSize = nil
            retryBeforeNativeMutation(request, in: webView)
            return
        }

        webView.window?.contentView?.layoutSubtreeIfNeeded()
        var logicalViewport = achievedLogicalViewport(
            transaction.projectedViewportSize,
            for: transaction.plan,
            committedScale: committedScale
        )
        managedFrameSize = achievedWebViewFrameSize(
            transaction.projectedFrameSize,
            for: transaction.plan,
            committedScale: committedScale
        )
        if !sizesMatch(transaction.logicalViewport, logicalViewport) {
            guard await reprepare(
                transaction,
                logicalViewport: logicalViewport,
                in: webView
            ) else {
                await recover(transaction, in: webView)
                return
            }
        } else {
            logicalViewport = transaction.logicalViewport
        }
        guard canFinishCommittedTransaction else { return }
        applyTrueScale(to: webView)
        var committedViewport: TextDocumentViewportSnapshot?
        if let timeout = try? request.deadlines.forward.remaining() {
            committedViewport = await bridge.commit(webView, request.revision, timeout)
        }
        guard canFinishCommittedTransaction else { return }
        guard committedViewport.map({ viewportMatches($0, expected: logicalViewport) }) == true else {
            await recover(transaction, in: webView)
            return
        }
        viewportState.acceptCommittedWindowMagnification(
            transaction.plan?.magnification ?? request.windowMagnification,
            updatesIntent: request.revision == transitionRevision
        )
    }

    private func viewportUpdate(
        for request: Request,
        pageWidth: CGFloat,
        logicalViewport: CGSize
    ) -> TextDocumentViewportUpdate {
        TextDocumentViewportUpdate(
            revision: request.revision,
            pageWidth: pageWidth,
            viewportSize: logicalViewport,
            anchor: .zero,
            resetsCamera: request.camera.resetsCamera,
            restoredScrollLeft: request.camera.restoredScrollLeft,
            restoredScrollTop: request.camera.restoredScrollTop,
            restoredCameraRemainder: request.camera.restoredCameraRemainder
        )
    }

    private func reprepare(
        _ transaction: PreparedTransaction,
        logicalViewport: CGSize,
        in webView: TextDocumentWebView
    ) async -> Bool {
        let update = viewportUpdate(
            for: transaction.request,
            pageWidth: logicalViewport.width,
            logicalViewport: logicalViewport
        )
        guard let timeout = try? transaction.request.deadlines.forward.remaining() else {
            return false
        }
        return await bridge.prepare(webView, update, timeout) != nil
            && canFinishCommittedTransaction
    }

    private func isCurrent(_ request: Request) -> Bool {
        !isInvalidated && !Task.isCancelled && request.revision == transitionRevision
    }

    private var canFinishCommittedTransaction: Bool {
        !isInvalidated && !Task.isCancelled
    }

    private func applyTrueScale(to webView: TextDocumentWebView) {
        guard abs(webView.magnification - 1) > 0.000_001 else { return }
        webView.setMagnification(1, centeredAt: .zero)
    }

    private func retryBeforeNativeMutation(_ request: Request, in webView: TextDocumentWebView) {
        guard request.revision == transitionRevision else { return }
        guard request.retryCount == 0,
              (try? request.deadlines.forward.check()) != nil
        else {
            viewportState.rejectOutstandingIntent()
            return
        }
        enqueue(
            windowMagnification: request.windowMagnification,
            camera: request.camera,
            windowScaler: request.windowScaler,
            retryCount: 1,
            deadlines: request.deadlines,
            in: webView
        )
    }

    private func recover(
        _ transaction: PreparedTransaction,
        in webView: TextDocumentWebView
    ) async {
        let request = transaction.request
        // A queued request was computed from the unaccepted native frame. A new
        // input that arrives during recovery is based on the restored intent and
        // remains queued behind this higher recovery revision.
        pendingRequest = nil
        viewportState.rejectOutstandingIntent()
        transitionRevision += 1
        let recoveryRevision = transitionRevision

        guard restoreNativeWindow(for: transaction, in: webView) else {
            failViewportRecovery(in: webView)
            return
        }
        webView.window?.contentView?.layoutSubtreeIfNeeded()
        let restoredViewportSize = projectedNativeViewportSize(for: nil, in: webView)
        guard sizesMatch(restoredViewportSize, transaction.baselineViewport.editorViewportSize)
        else {
            failViewportRecovery(in: webView)
            return
        }
        let update = TextDocumentViewportUpdate(
            revision: recoveryRevision,
            pageWidth: restoredViewportSize.width,
            viewportSize: restoredViewportSize,
            anchor: .zero,
            resetsCamera: true,
            restoredScrollLeft: transaction.baselineViewport.scrollOffset.x,
            restoredScrollTop: transaction.baselineViewport.scrollOffset.y,
            restoredCameraRemainder: transaction.baselineViewport.cameraRemainder
        )
        guard let prepareTimeout = try? request.deadlines.terminal.remaining(),
              await bridge.prepare(webView, update, prepareTimeout) != nil,
              let commitTimeout = try? request.deadlines.terminal.remaining(),
              let restored = await bridge.commit(webView, recoveryRevision, commitTimeout),
              restored.appliedRevision == recoveryRevision,
              viewportMatches(restored, expected: restoredViewportSize),
              cameraMatches(restored, transaction.baselineViewport)
        else {
            failViewportRecovery(in: webView)
            return
        }
    }

    private func restoreNativeWindow(
        for transaction: PreparedTransaction,
        in webView: TextDocumentWebView
    ) -> Bool {
        guard let plan = transaction.plan else { return true }
        guard let window = webView.window else { return false }
        let currentFrame = window.frame
        let recoveryPlan = ViewerWindowZoomPlan(
            sourceFrame: currentFrame,
            targetFrame: plan.sourceFrame,
            contentSize: window.contentRect(forFrameRect: plan.sourceFrame).size,
            sourceMagnification: plan.magnification,
            magnification: transaction.baselineWindowMagnification,
            anchor: plan.anchor,
            backingScale: plan.backingScale
        )
        managedFrameSize = transaction.sourceWebViewFrameSize
        guard transaction.request.windowScaler.commit(recoveryPlan) != nil else { return false }
        let tolerance = 0.5 / max(plan.backingScale, 1)
        return frameMatches(window.frame, plan.sourceFrame, tolerance: tolerance)
    }

    private func frameMatches(_ lhs: CGRect, _ rhs: CGRect, tolerance: CGFloat) -> Bool {
        abs(lhs.minX - rhs.minX) <= tolerance
            && abs(lhs.minY - rhs.minY) <= tolerance
            && abs(lhs.width - rhs.width) <= tolerance
            && abs(lhs.height - rhs.height) <= tolerance
    }

    private func cameraMatches(
        _ restored: TextDocumentViewportSnapshot,
        _ baseline: TextDocumentViewportSnapshot
    ) -> Bool {
        abs(restored.scrollOffset.x - baseline.scrollOffset.x) <= 1
            && abs(restored.scrollOffset.y - baseline.scrollOffset.y) <= 1
            && abs(restored.cameraRemainder.x - baseline.cameraRemainder.x) < 1
            && abs(restored.cameraRemainder.y - baseline.cameraRemainder.y) < 1
    }

    private func failViewportRecovery(in webView: TextDocumentWebView) {
        failTerminally(
            TextDocumentBridgeError.failed(code: "viewport_recovery_failed"),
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

    func consumesManagedFrame(in webView: TextDocumentWebView) -> Bool {
        guard let managedFrameSize else { return false }
        let tolerance = 0.5 / max(webView.window?.backingScaleFactor ?? 1, 1)
        let widthMatches = abs(webView.bounds.width - managedFrameSize.width) <= tolerance
        let heightMatches = abs(webView.bounds.height - managedFrameSize.height) <= tolerance
        guard widthMatches, heightMatches else { return false }
        self.managedFrameSize = nil
        return true
    }
}
