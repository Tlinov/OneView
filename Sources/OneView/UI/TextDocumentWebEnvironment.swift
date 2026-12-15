import AppKit
@preconcurrency import WebKit

/// Owns the reusable WebKit process seed for one presentation factory.
///
/// Every text surface receives a fresh nonpersistent data store and its own
/// Bridge coordinator. Retaining the configuration seed lets WebKit reuse its
/// process-pool bootstrap state instead of synchronously rebuilding the
/// user-font registry on every text visit. Memory pressure replaces the seed;
/// live views keep only the configuration copy that already belongs to them.
@MainActor
final class TextDocumentWebEnvironment {
    private let assetSchemeHandler: DocumentRendererAssetSchemeHandler
    let resourceSchemeHandler: DocumentResourceSchemeHandler

    private let memoryBudget: PresentationMemoryBudget
    private let pressureOwnerID = UUID()
    private let messageRouter: TextDocumentScriptMessageRouter
    private var configuration: WKWebViewConfiguration
    private(set) var configurationGeneration: UInt64 = 0
    private var pressureReleaseIsRegistered = false

    init(memoryBudget: PresentationMemoryBudget = .shared) {
        self.memoryBudget = memoryBudget
        assetSchemeHandler = DocumentRendererAssetSchemeHandler()
        resourceSchemeHandler = DocumentResourceSchemeHandler()
        messageRouter = TextDocumentScriptMessageRouter()
        configuration = Self.makeConfiguration(
            assetSchemeHandler: assetSchemeHandler,
            resourceSchemeHandler: resourceSchemeHandler,
            messageRouter: messageRouter
        )
    }

    deinit {
        let memoryBudget = memoryBudget
        let pressureOwnerID = pressureOwnerID
        Task {
            await memoryBudget.removePressureRelease(owner: pressureOwnerID)
        }
    }

    func prepareForUse() async {
        guard !pressureReleaseIsRegistered else { return }
        pressureReleaseIsRegistered = true
        await memoryBudget.registerPressureRelease(owner: pressureOwnerID) { [weak self] in
            await self?.releaseDormantProcessSeed()
        }
    }

    func makeWebView(
        frame: CGRect,
        coordinator: TextDocumentBridgeCoordinator
    ) -> TextDocumentWebView {
        // WKWebView copies its configuration during initialization. Replacing
        // the store here keeps documents isolated while the retained seed
        // preserves WebKit's process-launch work.
        configuration.websiteDataStore = .nonPersistent()
        let webView = TextDocumentWebView(frame: frame, configuration: configuration)
        messageRouter.register(coordinator, for: webView)
        return webView
    }

    func retire(_ webView: TextDocumentWebView) {
        messageRouter.unregister(webView)
    }

    func containsRoute(for webView: TextDocumentWebView) -> Bool {
        messageRouter.containsRoute(for: webView)
    }

    var configurationSeedIdentity: ObjectIdentifier {
        ObjectIdentifier(configuration)
    }

    private func releaseDormantProcessSeed() {
        configuration = Self.makeConfiguration(
            assetSchemeHandler: assetSchemeHandler,
            resourceSchemeHandler: resourceSchemeHandler,
            messageRouter: messageRouter
        )
        configurationGeneration &+= 1
    }

    private static func makeConfiguration(
        assetSchemeHandler: DocumentRendererAssetSchemeHandler,
        resourceSchemeHandler: DocumentResourceSchemeHandler,
        messageRouter: TextDocumentScriptMessageRouter
    ) -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.setURLSchemeHandler(
            assetSchemeHandler,
            forURLScheme: DocumentRendererAssetSchemeHandler.scheme
        )
        configuration.setURLSchemeHandler(
            resourceSchemeHandler,
            forURLScheme: DocumentResourceSchemeHandler.scheme
        )
        configuration.userContentController.add(
            messageRouter,
            name: TextDocumentBridgeCoordinator.messageHandlerName
        )
        configuration.userContentController.addUserScript(
            WKUserScript(
                source: scrollMetricsObserverScript,
                injectionTime: .atDocumentEnd,
                forMainFrameOnly: true
            )
        )
        return configuration
    }

    private static let scrollMetricsObserverScript = """
    (() => {
      const handler = () => globalThis.webkit?.messageHandlers?.oneviewDocument;
      let scroller = null;
      let content = null;
      let raf = 0;
      let pendingUser = false;
      let lastHeight = -1;
      const onScroll = () => schedule(true);
      const emit = () => {
        raf = 0;
        const s = scroller;
        const userScrolled = pendingUser;
        pendingUser = false;
        if (!s || !s.isConnected) return;
        const h = s.scrollHeight;
        const resized = lastHeight >= 0 && Math.abs(h - lastHeight) > 1;
        lastHeight = h;
        handler()?.postMessage({
          kind: "scrollMetrics",
          offsetY: s.scrollTop,
          contentHeight: h,
          visibleHeight: s.clientHeight,
          userScrolled: userScrolled && !resized,
        });
      };
      const schedule = (user) => {
        if (user) pendingUser = true;
        if (!raf) raf = requestAnimationFrame(emit);
      };
      const resizeObserver = new ResizeObserver(() => schedule(false));
      const attach = () => {
        const nextScroller = document.querySelector(".cm-scroller");
        const nextContent = document.querySelector(".cm-content");
        if (nextScroller !== scroller) {
          if (scroller) {
            scroller.removeEventListener("scroll", onScroll);
            resizeObserver.unobserve(scroller);
          }
          scroller = nextScroller;
          lastHeight = -1;
          if (scroller) {
            scroller.addEventListener("scroll", onScroll, { passive: true });
            resizeObserver.observe(scroller);
            schedule(false);
          }
        }
        if (nextContent !== content) {
          if (content) resizeObserver.unobserve(content);
          content = nextContent;
          if (content) {
            resizeObserver.observe(content);
            schedule(false);
          }
        }
      };
      if (document.body) {
        new MutationObserver(attach).observe(document.body, { childList: true, subtree: true });
        attach();
      }
    })();
    """
}
