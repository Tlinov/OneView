import AppKit
import OneView

/// Owns the NSApplication lifecycle and composes the app-level dependencies.
/// Window construction, presentation and observation belong to
/// `ViewerWindowCoordinator` and `ViewerWindowBinding`.
@MainActor
final class OneViewApplicationDelegate: NSObject, NSApplicationDelegate {
    let viewer: ViewerModel
    let controls = ViewerControls()

    private let associations: DefaultApplicationAssociationService
    private let updates: any OneViewUpdateChecking
    private let presentationTraceChannel: PresentationTraceNavigationChannel?
    private let runtimeVerification: OneViewRuntimeVerification?
    private var menuController: OneViewMenuController?
    private var pendingOpenURLs: [URL] = []
    private var terminationTask: Task<Void, Never>?

    private lazy var windowCoordinator = ViewerWindowCoordinator(
        viewer: viewer,
        controls: controls,
        presentationTraceChannel: presentationTraceChannel
    )
    private lazy var settingsWindowController = OneViewSettingsWindowController(
        preferences: viewer.preferences,
        associations: associations,
        associationsDidChange: { [weak self] in
            self?.viewer.refreshFolderCatalog()
        }
    )
    private lazy var helpWindowController = OneViewHelpWindowController()

    init(
        viewer: ViewerModel? = nil,
        preferences: OneViewPreferences? = nil,
        associations: DefaultApplicationAssociationService? = nil,
        updates: (any OneViewUpdateChecking)? = nil,
        presentationTraceChannel: PresentationTraceNavigationChannel? = nil,
        runtimeVerification: OneViewRuntimeVerification? = nil
    ) {
        let associationService = associations ?? DefaultApplicationAssociationService()
        self.associations = associationService
        self.updates = updates ?? UnavailableUpdateChecker.shared
        self.presentationTraceChannel = presentationTraceChannel
        self.runtimeVerification = runtimeVerification
        if let viewer {
            self.viewer = viewer
        } else if let runtimeVerification {
            self.viewer = runtimeVerification.makeViewer()
        } else {
            let preferences = preferences ?? OneViewPreferences(defaults: .standard)
            let discovery = FolderCatalogDiscovery(resolveAssignments: { [weak associationService] urls in
                guard let associationService else { return [] }
                return await associationService.assignedExtensions(for: urls)
            })
            self.viewer = ViewerModel(
                catalogDiscovery: discovery,
                preferences: preferences,
                documentOpened: { urls in
                    for url in urls where url.isFileURL {
                        RecentDocumentsStore.shared.note(url)
                    }
                }
            )
        }
    }

    func applicationWillFinishLaunching(_: Notification) {
        let menuController = OneViewMenuController(
            viewer: viewer,
            controls: controls,
            updates: updates,
            presentSettings: { [weak self] in
                self?.settingsWindowController.present()
            },
            presentHelp: { [weak self] in
                self?.helpWindowController.present()
            }
        )
        self.menuController = menuController
        NSApp.mainMenu = menuController.makeMainMenu()
    }

    func applicationDidFinishLaunching(_: Notification) {
        let window = windowCoordinator.viewerWindow()
        let openedAssetID = openPendingFile()
        windowCoordinator.requestPresentation(awaiting: openedAssetID)
        if let runtimeVerification {
            runtimeVerification.start(
                viewer: viewer,
                viewerWindow: window,
                settingsController: settingsWindowController,
                helpController: helpWindowController
            )
        }
    }

    func application(_: NSApplication, open urls: [URL]) {
        guard !urls.isEmpty else { return }
        pendingOpenURLs = urls
        guard windowCoordinator.hasWindow else { return }
        _ = windowCoordinator.viewerWindow()
        let openedAssetID = openPendingFile()
        windowCoordinator.requestPresentation(awaiting: openedAssetID)
    }

    func applicationShouldHandleReopen(
        _: NSApplication,
        hasVisibleWindows _: Bool
    ) -> Bool {
        windowCoordinator.presentViewer()
        return true
    }

    func applicationDidHide(_: Notification) {
        viewer.suspendPlayback()
    }

    func applicationDidBecomeActive(_: Notification) {
        guard viewer.preferences.folderNavigationMode == .systemAssignments else { return }
        viewer.refreshFolderCatalog()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard viewer.requiresTerminationPreparation else { return .terminateNow }
        guard terminationTask == nil else { return .terminateLater }

        terminationTask = Task { [weak self] in
            guard let self else {
                sender.reply(toApplicationShouldTerminate: false)
                return
            }
            let saved = await viewer.prepareForTermination()
            terminationTask = nil
            if !saved { NSSound.beep() }
            sender.reply(toApplicationShouldTerminate: saved)
        }
        return .terminateLater
    }

    private func openPendingFile() -> URL? {
        guard let first = pendingOpenURLs.first else { return nil }
        let urls = pendingOpenURLs
        pendingOpenURLs = []
        viewer.open(urls)
        return first.standardizedFileURL
    }
}
