import AppKit
@preconcurrency import WebKit

extension TextDocumentPresentationSurface {
    func checkpointCandidateViewport(
        _ candidate: TextDocumentBridgeCandidate,
        deadline: PresentationReadinessDeadline
    ) async throws -> TextDocumentBridgeCandidate {
        let checkpoint = try await webView.captureDocumentViewportCheckpoint(deadline: deadline)
        return coordinator.captureDeparture(for: candidate, checkpoint: checkpoint)
    }

    func stageCandidateViewport(
        _ candidate: TextDocumentBridgeCandidate,
        deadline: PresentationReadinessDeadline
    ) async throws {
        try await webView.stageDocumentViewport(
            scrollOffset: candidate.initialScrollTop,
            deadline: deadline
        )
    }

    func finishCommitFinalization() async {
        guard let commitFinalizationTask else { return }
        _ = await commitFinalizationTask.result
        self.commitFinalizationTask = nil
    }

    func restoreAfterFailedPreparation(
        _ candidate: TextDocumentBridgeCandidate,
        installed: Bool
    ) async throws {
        if installed {
            try await Task { @MainActor [self] in
                try await rollbackCandidate(candidate)
            }.value
            return
        }

        let deadline = readinessPolicy.rollbackDeadline(using: readinessClock)
        let cleanup = Task { @MainActor [self] in
            try await coordinator.discard(candidate, in: webView, deadline: deadline)
        }
        let receipt = try await cleanup.value
        if let receipt, receipt.status == "rolledBack" {
            try await proveExactFrame(
                documentID: receipt.visibleDocumentID,
                generation: receipt.visibleGeneration,
                deadline: deadline
            )
        }
        retireCover()
    }

    func ensureRenderableBounds() {
        if canvasView.bounds.width <= 0 || canvasView.bounds.height <= 0 {
            canvasView.frame.size = CGSize(width: 720, height: 520)
        }
        webView.frame = canvasView.bounds
        canvasView.layoutSubtreeIfNeeded()
        webView.layoutSubtreeIfNeeded()
    }

    func installExactCover(deadline: PresentationReadinessDeadline) async throws {
        guard coverView == nil else { return }
        let configuration = WKSnapshotConfiguration()
        configuration.rect = webView.bounds
        configuration.afterScreenUpdates = false
        let image = try await frameProbe.snapshot(
            of: webView,
            configuration: configuration,
            timeout: deadline.remaining()
        )
        try deadline.check()
        try Task.checkCancellation()
        let cover = NSImageView(frame: canvasView.bounds)
        cover.image = image
        cover.imageAlignment = .alignCenter
        cover.imageScaling = .scaleAxesIndependently
        cover.animates = false
        cover.autoresizingMask = [.width, .height]
        cover.wantsLayer = true
        cover.layer?.backgroundColor = NSColor.clear.cgColor
        cover.layer?.magnificationFilter = .linear
        cover.layer?.minificationFilter = .linear
        canvasView.addSubview(cover, positioned: .above, relativeTo: webView)
        coverView = cover
    }

    func proveFirstExactFrame(
        matching receipt: TextDocumentBridgeReceipt,
        deadline: PresentationReadinessDeadline
    ) async throws {
        let signposter = PresentationInstrumentation.signposter
        let interval = signposter.beginInterval(
            "FirstExactFrame",
            id: signposter.makeSignpostID()
        )
        defer { signposter.endInterval("FirstExactFrame", interval) }
        if let injectedFirstFrameProof {
            try await injectedFirstFrameProof(webView)
            try deadline.check()
            return
        }
        try await proveExactFrame(
            documentID: receipt.visibleDocumentID,
            generation: receipt.visibleGeneration,
            deadline: deadline
        )
    }

    func proveExactFrame(
        documentID: String,
        generation: Int,
        deadline: PresentationReadinessDeadline
    ) async throws {
        guard webView.bounds.width > 0, webView.bounds.height > 0 else {
            throw PresentationPreparationError.renderingFailed
        }
        async let bridgeReceipt = try frameProbe.animationFrameTextDocumentReceipt(
            in: webView,
            timeout: deadline.remaining()
        )
        let configuration = WKSnapshotConfiguration()
        configuration.rect = webView.bounds
        configuration.afterScreenUpdates = true
        async let snapshot = try frameProbe.snapshot(
            of: webView,
            configuration: configuration,
            timeout: deadline.remaining()
        )
        let receipt = try await bridgeReceipt
        _ = try await snapshot
        try deadline.check()
        guard receipt.visibleDocumentID == documentID,
              receipt.visibleGeneration == generation
        else { throw PresentationPreparationError.renderingFailed }
    }
}
