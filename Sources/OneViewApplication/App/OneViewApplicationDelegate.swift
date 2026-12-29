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
    private var recoveredDrafts: RecoveredTextDrafts?
    private var pendingOpenURLs: [URL] = []
    private var pendingDrawing: SVGOpeningRequest?
    private var terminationTask: Task<Void, Never>?
    private var secondaryWindowCoordinators: [ViewerWindowCoordinator] = []
    private weak var lastActiveWindowCoordinator: ViewerWindowCoordinator?

    private lazy var windowCoordinator = makeCoordinator(
        viewer: viewer,
        controls: controls,
        isPrimary: true
    )
    private lazy var settingsWindowController = OneViewSettingsWindowController(
        preferences: viewer.preferences,
        associations: associations,
        associationsDidChange: { [weak self] in
            guard let self else { return }
            for coordinator in allWindowCoordinators {
                coordinator.viewer.refreshFolderCatalog()
            }
        }
    )
    private lazy var helpWindowController = OneViewHelpWindowController()

    var allWindowCoordinators: [ViewerWindowCoordinator] {
        [windowCoordinator] + secondaryWindowCoordinators
    }

    var activeWindowCoordinator: ViewerWindowCoordinator {
        let coordinators = allWindowCoordinators
        if let keyWindow = NSApp.keyWindow {
            if let match = coordinators.first(where: { $0.window === keyWindow }) {
                return match
            }
        }
        if let mainWindow = NSApp.mainWindow {
            if let match = coordinators.first(where: { $0.window === mainWindow }) {
                return match
            }
        }
        if let lastActive = lastActiveWindowCoordinator, isRetainedActive(lastActive, in: coordinators) {
            return lastActive
        }
        if let visible = coordinators.last(where: { $0.window?.isVisible == true }) {
            return visible
        }
        return windowCoordinator
    }

    private func isRetainedActive(
        _ coordinator: ViewerWindowCoordinator,
        in coordinators: [ViewerWindowCoordinator]
    ) -> Bool {
        guard coordinators.contains(where: { $0 === coordinator }) else { return false }
        return coordinator.window?.isVisible == true || coordinator.window?.isMiniaturized == true
    }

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
        if viewer == nil, runtimeVerification == nil, presentationTraceChannel == nil {
            let store = OneViewDraftStore(
                directory: URL.applicationSupportDirectory.appendingPathComponent("com.oneview.viewer/Drafts"),
                profileID: "OneView"
            )
            self.viewer.draftStore = store
            recoveredDrafts = RecoveredTextDrafts(store: store)
        }
        super.init()
        self.viewer.openFilesHandler = { [weak self] urls in
            self?.openFiles(urls)
        }
    }

    func applicationWillFinishLaunching(_: Notification) {
        let fallbackViewer = viewer
        let fallbackControls = controls
        let menuController = OneViewMenuController(
            viewer: viewer,
            controls: controls,
            activeViewer: { [weak self] in
                self?.activeWindowCoordinator.viewer ?? fallbackViewer
            },
            activeControls: { [weak self] in
                self?.activeWindowCoordinator.controls ?? fallbackControls
            },
            updates: updates,
            presentSettings: { [weak self] in
                self?.settingsWindowController.present()
            },
            presentHelp: { [weak self] in
                self?.helpWindowController.present()
            }
        )
        if recoveredDrafts != nil {
            menuController.presentDrafts = { [weak self] in self?.showDrafts(automatic: false) }
        }
        self.menuController = menuController
        NSApp.mainMenu = menuController.makeMainMenu()
    }

    func applicationDidFinishLaunching(_: Notification) {
        let opening = pendingDrawing ?? initialDrawingRequest()
        pendingDrawing = nil
        let openedAssetID = openPendingFile(opening)
        let window = windowCoordinator.viewerWindow(prepareToOpen: openedAssetID != nil)
        windowCoordinator.requestPresentation(awaiting: openedAssetID)
        showDrafts(automatic: true)
        if let runtimeVerification {
            runtimeVerification.start(
                viewer: viewer,
                viewerWindow: window,
                settingsController: settingsWindowController,
                helpController: helpWindowController
            )
        }
    }

    private func showDrafts(automatic: Bool) {
        recoveredDrafts?.present(automatic: automatic) { [weak self] in self?.openFiles([$0]) }
    }

    func application(_: NSApplication, open urls: [URL]) {
        guard !urls.isEmpty else { return }
        guard windowCoordinator.hasWindow else {
            for url in urls where url.isFileURL && !pendingOpenURLs.contains(url) {
                pendingOpenURLs.append(url)
                // The first requested file is the selected one, even when
                // Launch Services delivers more URLs before launch completes.
                if pendingOpenURLs.count == 1 { pendingDrawing = initialDrawingRequest() }
            }
            return
        }
        openFiles(urls)
    }

    func applicationShouldHandleReopen(
        _: NSApplication,
        hasVisibleWindows _: Bool
    ) -> Bool {
        activeWindowCoordinator.presentViewer()
        return true
    }

    func applicationDidHide(_: Notification) {
        for coordinator in allWindowCoordinators {
            coordinator.viewer.suspendPlayback()
        }
    }

    func applicationDidBecomeActive(_: Notification) {
        guard viewer.preferences.folderNavigationMode == .systemAssignments else { return }
        for coordinator in allWindowCoordinators {
            coordinator.viewer.refreshFolderCatalog()
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let documentWindows = allWindowCoordinators
            .filter(\.viewer.requiresTerminationPreparation)
        guard !documentWindows.isEmpty else { return .terminateNow }
        guard terminationTask == nil else { return .terminateLater }

        terminationTask = Task { [weak self] in
            guard let self else {
                sender.reply(toApplicationShouldTerminate: false)
                return
            }
            defer { terminationTask = nil }
            var preparedViewers: [ViewerModel] = []
            for coordinator in documentWindows {
                guard await coordinator.viewer.prepareForTermination(in: coordinator.window) else {
                    for viewer in preparedViewers {
                        viewer.cancelTerminationPreparation()
                    }
                    sender.reply(toApplicationShouldTerminate: false)
                    return
                }
                preparedViewers.append(coordinator.viewer)
            }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func openFiles(_ urls: [URL]) {
        let fileURLs = urls.filter(\.isFileURL)
        guard let first = fileURLs.first else { return }
        let referenceWindow = activeWindowCoordinator.window
        let coordinator = targetCoordinator(for: fileURLs, referenceWindow: referenceWindow)
        _ = coordinator.viewerWindow(prepareToOpen: true)
        coordinator.viewer.open(fileURLs)
        coordinator.requestPresentation(awaiting: first.standardizedFileURL)
    }

    private func targetCoordinator(
        for fileURLs: [URL],
        referenceWindow: NSWindow?
    ) -> ViewerWindowCoordinator {
        if fileURLs.count == 1 {
            if let existing = allWindowCoordinators.first(where: { $0.matchesOpenFile(fileURLs[0]) }) {
                return existing
            }
        }
        let active = activeWindowCoordinator
        if active.canAcceptOpenInPlace {
            return active
        }
        if let idle = allWindowCoordinators.first(where: \.canAcceptOpenInPlace) {
            return idle
        }
        let siblingViewer = viewer.makeSiblingViewer()
        let siblingControls = ViewerControls()
        let coordinator = makeCoordinator(
            viewer: siblingViewer,
            controls: siblingControls,
            isPrimary: false
        )
        secondaryWindowCoordinators.append(coordinator)
        coordinator.cascadeWindow(from: referenceWindow ?? windowCoordinator.window)
        return coordinator
    }

    private func makeCoordinator(
        viewer: ViewerModel,
        controls: ViewerControls,
        isPrimary: Bool
    ) -> ViewerWindowCoordinator {
        let coordinator = ViewerWindowCoordinator(
            viewer: viewer,
            controls: controls,
            presentationTraceChannel: isPrimary ? presentationTraceChannel : nil
        )
        coordinator.windowDidBecomeActive = { [weak self] activeCoordinator in
            self?.lastActiveWindowCoordinator = activeCoordinator
        }
        coordinator.windowDidClose = { [weak self] closedCoordinator in
            guard let self else { return }
            secondaryWindowCoordinators.removeAll { $0 === closedCoordinator }
            if lastActiveWindowCoordinator === closedCoordinator {
                lastActiveWindowCoordinator = nil
            }
        }
        return coordinator
    }

    private func initialDrawingRequest() -> SVGOpeningRequest? {
        guard let url = pendingOpenURLs.first,
              url.pathExtension.lowercased() == "svg", let screen = NSScreen.main else { return nil }
        return viewer.candidateFactory.beginSVGOpening(
            url, backing: screen.backingScaleFactor, available: screen.visibleFrame.size,
            minimum: ViewerWindowSizingPolicy.minimumViewport
        )
    }

    private func openPendingFile(_ opening: SVGOpeningRequest?) -> URL? {
        guard let first = pendingOpenURLs.first else { return nil }
        let urls = pendingOpenURLs
        pendingOpenURLs = []
        viewer.open(urls, svgOpening: opening)
        return first.standardizedFileURL
    }
}
