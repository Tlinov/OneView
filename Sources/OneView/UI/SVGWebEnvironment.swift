import AppKit
@preconcurrency import WebKit

/// Owns one reusable WebKit process seed for SVG presentations.
///
/// One nonpersistent store lets WebKit reuse its process, while a unique custom
/// origin and a fresh user-content controller isolate every document. A blank
/// WebView keeps process-start work alive without receiving document bytes.
/// Memory pressure releases the store and seed; the next presentation rebuilds
/// both before loading.
@MainActor
final class SVGWebEnvironment {
    private let memoryBudget: PresentationMemoryBudget
    private let pressureOwnerID = UUID()
    private let resourceRouter: SVGResourceSchemeRouter
    private var websiteDataStore: WKWebsiteDataStore
    private var configuration: WKWebViewConfiguration
    private var dormantProcessSeed: WKWebView?
    private var pressureReleaseIsRegistered = false
    private(set) var configurationGeneration: UInt64 = 0

    init(memoryBudget: PresentationMemoryBudget = .shared) {
        self.memoryBudget = memoryBudget
        resourceRouter = SVGResourceSchemeRouter()
        let websiteDataStore = WKWebsiteDataStore.nonPersistent()
        self.websiteDataStore = websiteDataStore
        configuration = Self.makeConfiguration(
            resourceRouter: resourceRouter,
            websiteDataStore: websiteDataStore
        )
        dormantProcessSeed = Self.makeDormantProcessSeed(
            websiteDataStore: websiteDataStore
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
        resourceHandler: SVGResourceSchemeHandler,
        scriptPolicy: SVGScriptPolicy
    ) -> WKWebView {
        ensureDormantProcessSeed()
        resourceRouter.register(resourceHandler)
        configuration.userContentController = WKUserContentController()
        let webpagePreferences = WKWebpagePreferences()
        webpagePreferences.allowsContentJavaScript = scriptPolicy.allowsJavaScript
        configuration.defaultWebpagePreferences = webpagePreferences
        return WKWebView(frame: frame, configuration: configuration)
    }

    func retire(_ resourceHandler: SVGResourceSchemeHandler) {
        resourceRouter.retire(resourceHandler)
    }

    func containsRoute(for resourceHandler: SVGResourceSchemeHandler) -> Bool {
        resourceRouter.containsRoute(for: resourceHandler)
    }

    var processSeedIdentity: ObjectIdentifier? {
        dormantProcessSeed.map(ObjectIdentifier.init)
    }

    private func releaseDormantProcessSeed() {
        dormantProcessSeed?.stopLoading()
        dormantProcessSeed = nil
        websiteDataStore = .nonPersistent()
        configuration = Self.makeConfiguration(
            resourceRouter: resourceRouter,
            websiteDataStore: websiteDataStore
        )
        configurationGeneration &+= 1
    }

    private func ensureDormantProcessSeed() {
        guard dormantProcessSeed == nil else { return }
        dormantProcessSeed = Self.makeDormantProcessSeed(
            websiteDataStore: websiteDataStore
        )
    }

    private static func makeConfiguration(
        resourceRouter: SVGResourceSchemeRouter,
        websiteDataStore: WKWebsiteDataStore
    ) -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = websiteDataStore
        configuration.setURLSchemeHandler(
            resourceRouter,
            forURLScheme: SVGResourceSchemeHandler.scheme
        )
        return configuration
    }

    private static func makeDormantProcessSeed(
        websiteDataStore: WKWebsiteDataStore
    ) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = websiteDataStore
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.loadHTMLString("<!doctype html><meta charset=utf-8>", baseURL: nil)
        return webView
    }
}
