@preconcurrency import WebKit

/// WebKit delays process launch until a page is used. During consecutive SVG
/// opens, overlap that launch with the current navigation. A page is handed
/// off once and never returns here, even if its navigation is cancelled.
@MainActor
final class SVGWebViewLookahead {
    /// Keep at most one unused process across windows, without sharing a page
    /// or extending the lifetime of the factory that owns it.
    private weak static var owner: SVGWebViewLookahead?

    private let idleLimit: Duration
    private var lastStart: ContinuousClock.Instant?
    private weak var lastView: WKWebView?
    private var pending: (view: WKWebView, policy: SVGScriptPolicy)?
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
        let now = ContinuousClock.now
        let previous = lastStart
        lastStart = now
        lastView = view
        // A single open or a recovery of the same page predicts no further work.
        guard let previous, now - previous < idleLimit, pending == nil else { return }
        Self.owner?.discard()
        Self.owner = self
        let next = makeView()
        pending = (next, policy)
        // Start WebContent in the isolated client world on the initial empty
        // page. This creates no navigation, document route or history entry.
        next.evaluateJavaScript("document.readyState", in: nil, in: .defaultClient) { [weak self, weak next] result in
            guard let self, let next, pending?.view === next else { return }
            if case .failure = result { discard() }
        }
        expiry = Task { [weak self, weak next, idleLimit] in
            try? await Task.sleep(for: idleLimit)
            guard !Task.isCancelled, let self, let next, pending?.view === next else { return }
            discard()
        }
    }

    func take(matching policy: SVGScriptPolicy) -> WKWebView? {
        guard let pending else { return nil }
        discard()
        guard pending.policy == policy, let lastStart, ContinuousClock.now - lastStart < idleLimit else { return nil }
        return pending.view
    }

    func reset() {
        discard()
        lastStart = nil
        lastView = nil
    }

    private func discard() {
        if Self.owner === self { Self.owner = nil }
        expiry?.cancel()
        expiry = nil
        pending = nil
    }
}
