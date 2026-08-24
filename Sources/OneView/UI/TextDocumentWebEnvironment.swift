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
        return configuration
    }
}
