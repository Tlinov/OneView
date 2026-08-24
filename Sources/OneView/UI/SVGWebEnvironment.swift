import AppKit
@preconcurrency import WebKit

/// Owns one reusable WebKit process seed for SVG presentations.
///
/// A fresh nonpersistent data store and user-content controller isolate each
/// document. A blank, separately isolated WebView keeps WebKit's process-start
/// work alive without ever receiving document bytes. Memory pressure releases
/// that dormant view; the next presentation recreates it before loading.
@MainActor
final class SVGWebEnvironment {
    private let memoryBudget: PresentationMemoryBudget
    private let pressureOwnerID = UUID()
    private let resourceRouter: SVGResourceSchemeRouter
    private var configuration: WKWebViewConfiguration
    private var dormantProcessSeed: WKWebView?
    private var pressureReleaseIsRegistered = false
    private(set) var configurationGeneration: UInt64 = 0

    init(memoryBudget: PresentationMemoryBudget = .shared) {
        self.memoryBudget = memoryBudget
        resourceRouter = SVGResourceSchemeRouter()
        configuration = Self.makeConfiguration(resourceRouter: resourceRouter)
        dormantProcessSeed = Self.makeDormantProcessSeed()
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
        configuration.websiteDataStore = .nonPersistent()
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
        configuration = Self.makeConfiguration(resourceRouter: resourceRouter)
        configurationGeneration &+= 1
    }

    private func ensureDormantProcessSeed() {
        guard dormantProcessSeed == nil else { return }
        dormantProcessSeed = Self.makeDormantProcessSeed()
    }

    private static func makeConfiguration(
        resourceRouter: SVGResourceSchemeRouter
    ) -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(
            resourceRouter,
            forURLScheme: SVGResourceSchemeHandler.scheme
        )
        return configuration
    }

    private static func makeDormantProcessSeed() -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.loadHTMLString("<!doctype html><meta charset=utf-8>", baseURL: nil)
        return webView
    }
}
