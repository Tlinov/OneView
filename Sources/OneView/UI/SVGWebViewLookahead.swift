@preconcurrency import WebKit

/// One idle view across all windows. A fresh view can host any document.
/// A retired drawing can only be replaced by another passive drawing.
@MainActor
final class SVGWebViewLookahead {
    private struct PendingPage {
        let id = UUID()
        let view: WKWebView
        let policy: SVGScriptPolicy
        let expires: ContinuousClock.Instant
        let drawingOnly: Bool
        weak var previousOwner: SVGPresentationController?
    }

    private weak static var owner: SVGWebViewLookahead?

    private let idleLimit: Duration
    private weak var lastView: WKWebView?
    private var pending: PendingPage?
    private var expiry: Task<Void, Never>?

    init(idleLimit: Duration = .seconds(5)) {
        self.idleLimit = idleLimit
    }

    deinit {
        expiry?.cancel()
    }

    var pendingPageID: ObjectIdentifier? {
        pending.map { ObjectIdentifier($0.view) }
    }

    func recordNavigation(in view: WKWebView, policy: SVGScriptPolicy, makeView: () -> WKWebView) {
        guard lastView !== view else { return }
        lastView = view
        guard let id = reserve(policy: policy, makeView: makeView) else { return }
        // The current navigation already started the shared graphics process.
        launch(id, script: "document.readyState")
    }

    func reserve(
        policy: SVGScriptPolicy,
        retiring owner: SVGPresentationController? = nil,
        makeView: () -> WKWebView
    ) -> UUID? {
        guard pending == nil else { return nil }
        Self.owner?.discard()
        Self.owner = self
        let expires = ContinuousClock.now.advanced(by: idleLimit)
        let page = PendingPage(
            view: makeView(), policy: policy, expires: expires,
            drawingOnly: owner != nil, previousOwner: owner
        )
        pending = page
        expiry = Task { [weak self, id = page.id] in
            try? await Task.sleep(until: expires, clock: .continuous)
            guard !Task.isCancelled else { return }
            self?.cancel(id)
        }
        return page.id
    }

    func startGraphics(_ id: UUID) {
        // WebContent only connects to the graphics process on a drawing command.
        // Clear the smallest offscreen surface on the initial empty page. There
        // is no navigation, document route, DOM mutation or pixel readback.
        launch(id, script: "new OffscreenCanvas(1, 1).getContext('2d')?.clearRect(0, 0, 1, 1)")
    }

    private func launch(_ id: UUID, script: String) {
        guard let pending, pending.id == id else { return }
        pending.view.evaluateJavaScript(script, in: nil, in: .defaultClient) { [weak self] result in
            if case .failure = result { self?.cancel(id) }
        }
    }

    func cancel(_ id: UUID) {
        if pending?.id == id { discard() }
    }

    func take(matching policy: SVGScriptPolicy, forDrawing: Bool = false) -> WKWebView? {
        guard let pending else { return nil }
        discard()
        guard pending.policy == policy, ContinuousClock.now < pending.expires else { return nil }
        let view = pending.view
        if pending.drawingOnly {
            guard forDrawing, pending.previousOwner == nil, view.superview == nil,
                  view.navigationDelegate == nil, !view.isLoading,
                  !view.canGoBack, !view.canGoForward, view.backForwardList.currentItem == nil
            else { return nil }
            // Keep the retired document covered until the new viewport is proven.
            view.alphaValue = 0
            if view.magnification != 1 { view.setMagnification(1, centeredAt: .zero) }
        }
        return view
    }

    func reset() {
        discard()
        lastView = nil
    }

    private func discard() {
        if Self.owner === self { Self.owner = nil }
        expiry?.cancel()
        expiry = nil
        pending = nil
    }
}
