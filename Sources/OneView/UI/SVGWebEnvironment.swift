import AppKit
@preconcurrency import WebKit

/// Owns one reusable WebKit process seed for SVG presentations.
///
/// A fresh nonpersistent data store and user-content controller isolate each
/// document. The retained configuration preserves only WebKit's process-start
/// work, and memory pressure replaces that dormant seed.
@MainActor
final class SVGWebEnvironment {
    private let memoryBudget: PresentationMemoryBudget
    private let pressureOwnerID = UUID()
    private let resourceRouter: SVGResourceSchemeRouter
    private var configuration: WKWebViewConfiguration
    private var pressureReleaseIsRegistered = false
    private(set) var configurationGeneration: UInt64 = 0

    init(memoryBudget: PresentationMemoryBudget = .shared) {
        self.memoryBudget = memoryBudget
        resourceRouter = SVGResourceSchemeRouter()
        configuration = Self.makeConfiguration(resourceRouter: resourceRouter)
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

    var configurationSeedIdentity: ObjectIdentifier {
        ObjectIdentifier(configuration)
    }

    private func releaseDormantProcessSeed() {
        configuration = Self.makeConfiguration(resourceRouter: resourceRouter)
        configurationGeneration &+= 1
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
}
