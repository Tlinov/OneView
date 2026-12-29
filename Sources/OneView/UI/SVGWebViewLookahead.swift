@preconcurrency import WebKit

/// WebKit delays process launch until a page is used. During consecutive SVG
/// opens, overlap that launch with the current navigation. A page is handed
/// off once and never returns here, even if its navigation is cancelled.
@MainActor
final class SVGWebViewLookahead {
    private struct PendingPage {
        let view: WKWebView
        let policy: SVGScriptPolicy
        let expires: ContinuousClock.Instant
    }

    /// Keep at most one unused process across windows, without sharing a page
    /// or extending the lifetime of the factory that owns it.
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
        guard pending == nil else { return }
        Self.owner?.discard()
        Self.owner = self
        let next = makeView()
        let expires = ContinuousClock.now.advanced(by: idleLimit)
        pending = PendingPage(view: next, policy: policy, expires: expires)
        // Start WebContent in the isolated client world on the initial empty
        // page. This creates no navigation, document route or history entry.
        next.evaluateJavaScript("document.readyState", in: nil, in: .defaultClient) { [weak self, weak next] result in
            guard let self, let next, pending?.view === next else { return }
            if case .failure = result { discard() }
        }
        expiry = Task { [weak self, weak next] in
            try? await Task.sleep(until: expires, clock: .continuous)
            guard !Task.isCancelled, let self, let next, pending?.view === next else { return }
            discard()
        }
    }

    func take(matching policy: SVGScriptPolicy) -> WKWebView? {
        guard let pending else { return nil }
        discard()
        guard pending.policy == policy, ContinuousClock.now < pending.expires else { return nil }
        return pending.view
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
