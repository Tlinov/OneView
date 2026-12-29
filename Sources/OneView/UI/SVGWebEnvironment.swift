import AppKit
@preconcurrency import WebKit

/// Each SVG owns a unique document origin and route. Only passive drawings
/// may transfer a renderer after its previous presentation has ended.
@MainActor
final class SVGWebEnvironment {
    private let memoryBudget: PresentationMemoryBudget
    private let pressureOwnerID = UUID()
    private let resourceRouter: SVGResourceSchemeRouter
    private var configuration: WKWebViewConfiguration?
    private weak var initialView: WKWebView?
    private var didNavigate = false
    private var sequence: UInt64 = 0
    private var pressureReleaseIsRegistered = false
    private let lookahead: SVGWebViewLookahead?
    private let drawingViews = NSHashTable<WKWebView>.weakObjects()
    private var didMountDrawing = false

    init(
        memoryBudget: PresentationMemoryBudget = .shared,
        lookahead: SVGWebViewLookahead? = SVGWebViewLookahead()
    ) {
        self.memoryBudget = memoryBudget
        self.lookahead = lookahead
        resourceRouter = SVGResourceSchemeRouter()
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
        await memoryBudget.registerPressureRelease(owner: pressureOwnerID) { [weak self] in
            await self?.releaseConfiguration()
        }
        pressureReleaseIsRegistered = true
    }

    func reserveFirstPage(scriptPolicy: SVGScriptPolicy) async -> UUID? {
        guard !didNavigate, initialView == nil, let lookahead, lookahead.pendingPageID == nil else { return nil }
        let current = sequence
        await prepareForUse()
        guard current == sequence, !Task.isCancelled, !didNavigate, initialView == nil else { return nil }
        return lookahead.reserve(policy: scriptPolicy) {
            freshView(frame: .zero, scriptPolicy: scriptPolicy)
        }
    }

    func anticipateFirstPage(scriptPolicy: SVGScriptPolicy) async -> UUID? {
        guard let id = await reserveFirstPage(scriptPolicy: scriptPolicy) else { return nil }
        // Both WKWebView creation and the first script submission can perform
        // synchronous work. Give a waiting visible load a chance to take over.
        await Task.yield()
        guard !Task.isCancelled else {
            cancelReservation(id)
            return nil
        }
        lookahead?.startGraphics(id)
        return id
    }

    func cancelReservation(_ id: UUID) {
        lookahead?.cancel(id)
    }

    func makeWebView(
        frame: CGRect,
        resourceHandler: SVGResourceSchemeHandler,
        scriptPolicy: SVGScriptPolicy,
        forDrawing: Bool = false
    ) -> WKWebView {
        resourceRouter.register(resourceHandler)
        let view = lookahead?.take(matching: scriptPolicy, forDrawing: forDrawing)
            ?? freshView(frame: frame, scriptPolicy: scriptPolicy)
        if forDrawing { drawingViews.add(view) }
        if view.frame != frame { view.frame = frame }
        if !didNavigate { initialView = view }
        return view
    }

    func navigationStarted(in view: WKWebView, scriptPolicy: SVGScriptPolicy) {
        // The first page also starts the WebKit services. Give its navigation
        // priority, then overlap the next launch with first-frame confirmation.
        guard didNavigate, !drawingViews.contains(view) else { return }
        prepareNextPage(for: view, scriptPolicy: scriptPolicy)
    }

    func navigationFinished(in view: WKWebView, scriptPolicy: SVGScriptPolicy) {
        guard view === initialView else { return }
        didNavigate = true
        initialView = nil
        guard !drawingViews.contains(view) else { return }
        prepareNextPage(for: view, scriptPolicy: scriptPolicy)
    }

    func drawingDidMount(in view: WKWebView, scriptPolicy: SVGScriptPolicy) {
        // The first visible drawing needs a second view to stage its successor.
        // After the handoff the previous view becomes the next staging surface.
        guard !didMountDrawing, drawingViews.contains(view) else { return }
        didMountDrawing = true
        prepareNextPage(for: view, scriptPolicy: scriptPolicy)
    }

    private func prepareNextPage(for view: WKWebView, scriptPolicy: SVGScriptPolicy) {
        guard let lookahead, configuration?.websiteDataStore === view.configuration.websiteDataStore else { return }
        lookahead.recordNavigation(in: view, policy: scriptPolicy) {
            freshView(frame: .zero, scriptPolicy: scriptPolicy)
        }
    }

    func endSequence() {
        sequence &+= 1
        initialView = nil
        drawingViews.removeAllObjects()
        didMountDrawing = false
        lookahead?.reset()
    }

    var pendingPageID: ObjectIdentifier? {
        lookahead?.pendingPageID
    }

    private func freshView(frame: CGRect, scriptPolicy: SVGScriptPolicy) -> WKWebView {
        let configuration = configuration ?? Self.makeConfiguration(resourceRouter: resourceRouter)
        self.configuration = configuration
        configuration.userContentController = WKUserContentController()
        // The data store is shared, but each document owns its offline policy.
        configuration.preferences = WKPreferences()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        let webpagePreferences = WKWebpagePreferences()
        webpagePreferences.allowsContentJavaScript = scriptPolicy.allowsJavaScript
        configuration.defaultWebpagePreferences = webpagePreferences
        return WKWebView(frame: frame, configuration: configuration)
    }

    func retire(_ resourceHandler: SVGResourceSchemeHandler, drawing: SVGPresentationController? = nil) {
        resourceRouter.retire(resourceHandler)
        guard let drawing, let lookahead else { return }
        let view = drawing.canvasView.renderingView
        guard drawingViews.contains(view), view.superview === drawing.canvasView,
              view.url == resourceHandler.sourceURL, !view.isLoading,
              view.backForwardList.currentItem == nil else { return }
        drawingViews.remove(view)
        _ = lookahead.reserve(policy: drawing.scriptPolicy, retiring: drawing) {
            view.removeFromSuperview()
            view.configuration.userContentController.removeAllUserScripts()
            return view
        }
    }

    func containsRoute(for resourceHandler: SVGResourceSchemeHandler) -> Bool {
        resourceRouter.containsRoute(for: resourceHandler)
    }

    private func releaseConfiguration() {
        endSequence()
        didNavigate = false
        configuration = nil
    }

    private static func makeConfiguration(
        resourceRouter: SVGResourceSchemeRouter
    ) -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        // Connect this ephemeral store to WebKit's network process in parallel
        // with GPU setup. This local policy query reads no cookies or URLs.
        configuration.websiteDataStore.httpCookieStore.getCookiePolicy { _ in }
        configuration.setURLSchemeHandler(
            resourceRouter,
            forURLScheme: SVGResourceSchemeHandler.scheme
        )
        return configuration
    }
}
