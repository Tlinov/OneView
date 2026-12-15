import Foundation

extension TextDocumentWebView {
    func captureDocumentViewportCheckpoint(
        deadline: PresentationReadinessDeadline
    ) async throws -> TextDocumentViewportCheckpoint {
        try await viewportController.captureCheckpoint(in: self, deadline: deadline)
    }

    func stageDocumentViewport(
        scrollOffset: CGFloat,
        deadline: PresentationReadinessDeadline
    ) async throws {
        try await viewportController.stageDocument(
            in: self,
            restoredScrollTop: scrollOffset,
            deadline: deadline
        )
    }

    func restoreDocumentViewport(
        _ checkpoint: TextDocumentViewportCheckpoint,
        deadline: PresentationReadinessDeadline
    ) async throws {
        try await viewportController.restoreDocument(checkpoint, in: self, deadline: deadline)
    }

    func prepareViewport(
        _ update: TextDocumentViewportUpdate,
        frameProbe: WebKitFrameProbe = WebKitFrameProbe(),
        timeout: Duration = TextDocumentViewportTimingPolicy.production.forwardTimeout
    ) async -> TextDocumentViewportSnapshot? {
        let reply = await viewportResponse(
            TextDocumentViewportUpdate.prepareScript,
            arguments: ["payload": update.bridgePayload],
            frameProbe: frameProbe,
            timeout: timeout
        )
        guard let status = reply?["status"] as? String, status == "prepared" || status == "applied" else { return nil }
        return TextDocumentViewportSnapshot(bridgeValue: reply)
    }

    func commitViewport(
        revision: Int,
        frameProbe: WebKitFrameProbe = WebKitFrameProbe(),
        timeout: Duration = TextDocumentViewportTimingPolicy.production.forwardTimeout
    ) async -> TextDocumentViewportSnapshot? {
        let reply = await viewportResponse(
            TextDocumentViewportUpdate.commitScript,
            arguments: ["revision": revision],
            frameProbe: frameProbe,
            timeout: timeout
        )
        guard reply?["status"] as? String == "applied" else { return nil }
        return TextDocumentViewportSnapshot(bridgeValue: reply)
    }

    func captureViewport(
        frameProbe: WebKitFrameProbe = WebKitFrameProbe(),
        timeout: Duration = TextDocumentViewportTimingPolicy.production.forwardTimeout
    ) async -> TextDocumentViewportSnapshot? {
        let reply = await viewportResponse(
            TextDocumentViewportUpdate.stateScript,
            arguments: [:],
            frameProbe: frameProbe,
            timeout: timeout
        )
        return TextDocumentViewportSnapshot(bridgeValue: reply)
    }

    private func viewportResponse(
        _ script: String,
        arguments: [String: Any],
        frameProbe: WebKitFrameProbe,
        timeout: Duration
    ) async -> [String: Any]? {
        guard !Task.isCancelled else { return nil }
        let value = try? await frameProbe.callAsyncJavaScript(script, arguments: arguments, in: self, timeout: timeout)
        return Task.isCancelled ? nil : value as? [String: Any]
    }
}
