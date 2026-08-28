import AppKit

extension TextDocumentViewportController {
    func enqueue(
        windowMagnification: CGFloat,
        camera: Camera,
        windowScaler: TextDocumentWindowScaler,
        retryCount: Int = 0,
        in webView: TextDocumentWebView
    ) {
        guard isActive, !isInvalidated else { return }
        transitionRevision += 1
        pendingRequest = Request(
            revision: transitionRevision,
            windowMagnification: windowMagnification,
            camera: camera,
            windowScaler: windowScaler,
            retryCount: retryCount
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
        guard await prepareViewportOperation(webView, update), isCurrent(request) else { return nil }
        return PreparedTransaction(
            request: request,
            plan: plan,
            projectedViewportSize: projectedViewportSize,
            projectedFrameSize: projectedWebViewFrameSize(for: plan, in: webView),
            logicalViewport: logicalViewport,
            update: update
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
            retry(request, in: webView)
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
                retry(request, in: webView)
                return
            }
        } else {
            logicalViewport = transaction.logicalViewport
        }
        guard canFinishCommittedTransaction else { return }
        applyTrueScale(to: webView)
        let committedViewport = await webView.commitViewport(revision: request.revision)
        guard canFinishCommittedTransaction else { return }
        guard committedViewport.map({ viewportMatches($0, expected: logicalViewport) }) == true else {
            retry(request, in: webView)
            return
        }
        if request.revision == transitionRevision {
            viewportState.acceptCommittedWindowMagnification(
                transaction.plan?.magnification ?? request.windowMagnification
            )
        }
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
        return await webView.prepareViewport(update) && canFinishCommittedTransaction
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

    private func retry(_ request: Request, in webView: TextDocumentWebView) {
        guard request.retryCount == 0, request.revision == transitionRevision else { return }
        enqueue(
            windowMagnification: request.windowMagnification,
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
