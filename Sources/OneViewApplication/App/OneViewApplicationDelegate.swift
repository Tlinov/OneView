import AppKit
import Combine
import OneView
import SwiftUI

@MainActor
final class OneViewApplicationDelegate: NSObject, NSApplicationDelegate {
    let viewer: ViewerModel
    let controls = ViewerControls()
    private let associations: DefaultApplicationAssociationService
    private let updates: any OneViewUpdateChecking
    private let presentationTraceChannel: PresentationTraceNavigationChannel?
    private let runtimeVerification: OneViewRuntimeVerification?
    private var window: NSWindow?
    private weak var preparationHostView: PresentationPreparationHostView?
    private weak var viewerHostingView: NSHostingView<ViewerWindowRoot>?
    private var menuController: OneViewMenuController?
    private var observations = Set<AnyCancellable>()
    private lazy var presentationGeometry = ViewerPresentationGeometryController(
        preferences: viewer.preferences
    )
    private var pendingOpenURLs: [URL] = []
    private var pendingWindowPresentationAssetID: URL?
    private var windowPresentationTask: Task<Void, Never>?
    private var terminationTask: Task<Void, Never>?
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
}

extension OneViewApplicationDelegate {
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
        let window = viewerWindow()
        let openedAssetID = openPendingFile()
        requestPresentation(of: window, awaiting: openedAssetID)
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
        guard let window else { return }
        let openedAssetID = openPendingFile()
        requestPresentation(of: window, awaiting: openedAssetID)
    }

    func applicationShouldHandleReopen(
        _: NSApplication,
        hasVisibleWindows _: Bool
    ) -> Bool {
        presentViewer()
        return true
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

    private func presentViewer() {
        pendingWindowPresentationAssetID = nil
        windowPresentationTask?.cancel()
        windowPresentationTask = nil
        let window = viewerWindow()
        let frame = window.frame
        present(window)
        window.setFrame(frame, display: true)
    }

    private func viewerWindow() -> NSWindow {
        window ?? makeWindow()
    }

    private func present(_ window: NSWindow) {
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func requestPresentation(of window: NSWindow, awaiting assetID: URL? = nil) {
        guard !window.isVisible else {
            pendingWindowPresentationAssetID = nil
            windowPresentationTask?.cancel()
            windowPresentationTask = nil
            present(window)
            return
        }
        if let assetID {
            let normalizedAssetID = assetID.standardizedFileURL
            let isCommitted = committedAssetID(in: viewer.state) == normalizedAssetID
                && viewer.pendingAsset?.id != normalizedAssetID
                && viewer.pendingCandidate == nil
            if isCommitted {
                pendingWindowPresentationAssetID = nil
                presentCommitted(window)
                return
            }
            windowPresentationTask?.cancel()
            windowPresentationTask = nil
            pendingWindowPresentationAssetID = normalizedAssetID
            presentPendingWindowIfReady(
                window,
                state: viewer.state,
                pendingAsset: viewer.pendingAsset,
                pendingCandidate: viewer.pendingCandidate
            )
        } else if pendingWindowPresentationAssetID == nil {
            presentCommitted(window)
        }
    }

    private func presentPendingWindowIfReady(
        _ window: NSWindow,
        state: ViewerModel.State,
        pendingAsset: ImageAsset?,
        pendingCandidate: PresentationCandidate?
    ) {
        guard let pendingWindowPresentationAssetID,
              committedAssetID(in: state) == pendingWindowPresentationAssetID,
              pendingAsset?.id != pendingWindowPresentationAssetID
        else { return }
        if pendingCandidate?.state == .committed {
            refreshHiddenViewerHost()
            return
        }
        guard pendingCandidate == nil else { return }
        windowPresentationTask?.cancel()
        windowPresentationTask = Task { [weak self, weak window] in
            await Task.yield()
            guard let self, let window, !Task.isCancelled,
                  self.pendingWindowPresentationAssetID == pendingWindowPresentationAssetID,
                  committedAssetID(in: viewer.state) == pendingWindowPresentationAssetID,
                  viewer.pendingAsset?.id != pendingWindowPresentationAssetID,
                  viewer.pendingCandidate == nil
            else { return }
            window.contentView?.layoutSubtreeIfNeeded()
            self.pendingWindowPresentationAssetID = nil
            windowPresentationTask = nil
            presentCommitted(window)
        }
    }

    /// A hidden SwiftUI graph defers observed-state updates. Reassigning the
    /// root refreshes the same host; the family's first `updateNSView` remains
    /// the only mount receipt, and the window stays hidden until that receipt.
    private func refreshHiddenViewerHost() {
        guard let viewerHostingView else { return }
        viewerHostingView.rootView = makeViewerRootView()
        viewerHostingView.layoutSubtreeIfNeeded()
    }

    private func presentCommitted(_ window: NSWindow) {
        fit(window: window, state: viewer.state, force: true)
        window.contentView?.layoutSubtreeIfNeeded()
        present(window)
    }
}

private extension OneViewApplicationDelegate {
    private func makeWindow() -> NSWindow {
        let hostingView = makeViewerHostingView(
            frame: CGRect(origin: .zero, size: ViewerPresentationGeometryController.emptyContentSize)
        )
        viewerHostingView = hostingView
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: ViewerPresentationGeometryController.emptyContentSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        configure(window, contentView: hostingView)
        presentationGeometry.attach(to: window)
        observe(window)
        updateDisplay(for: window)
        return window
    }

    private func makeViewerHostingView(frame: CGRect) -> NSHostingView<ViewerWindowRoot> {
        let hostingView = NSHostingView(rootView: makeViewerRootView())
        hostingView.sizingOptions = []
        hostingView.frame = frame
        hostingView.autoresizingMask = [.width, .height]
        return hostingView
    }

    private func makeViewerRootView() -> ViewerWindowRoot {
        ViewerWindowRoot(
            viewer: viewer,
            controls: controls,
            presentationGeometry: presentationGeometry,
            presentationTraceChannel: presentationTraceChannel
        )
    }

    private func openPendingFile() -> URL? {
        guard let first = pendingOpenURLs.first else { return nil }
        let urls = pendingOpenURLs
        pendingOpenURLs = []
        viewer.open(urls)
        return first.standardizedFileURL
    }

    private func committedAssetID(in state: ViewerModel.State) -> URL? {
        switch state {
        case let .presented(asset, _), let .failed(asset, _):
            asset.id
        case .empty:
            nil
        }
    }

    private func configure(_ window: NSWindow, contentView: NSView) {
        let container = NSView(frame: CGRect(
            origin: .zero,
            size: ViewerPresentationGeometryController.emptyContentSize
        ))
        let preparationHostView = PresentationPreparationHostView(frame: container.bounds)
        preparationHostView.autoresizingMask = [.width, .height]
        container.addSubview(preparationHostView)
        self.preparationHostView = preparationHostView
        contentView.frame = container.bounds
        contentView.autoresizingMask = [.width, .height]
        container.addSubview(contentView)
        window.contentView = container
        window.setContentSize(ViewerPresentationGeometryController.emptyContentSize)
        window.title = "OneView"
        window.setAccessibilityIdentifier("viewer.window")
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.isRestorable = false
        window.isReleasedWhenClosed = false
        window.backgroundColor = NSColor(red: 0.035, green: 0.037, blue: 0.043, alpha: 1)
        window.tabbingMode = .disallowed
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.center()
        self.window = window
    }

    private func observe(_ window: NSWindow) {
        observeViewerChrome(in: window)
        observeViewerAccessibility()

        viewer.$pendingCandidate
            .sink { [weak self] candidate in
                let presentation = candidate?.mountsPendingSurface == true
                    ? candidate?.presentation
                    : nil
                self?.preparationHostView?.mount(presentation)
            }
            .store(in: &observations)

        viewer.$state.sink { [weak self, weak window] state in
            guard let self, let window else { return }
            fit(window: window, state: state)
        }
        .store(in: &observations)

        viewer.$state.combineLatest(viewer.$pendingAsset, viewer.$pendingCandidate)
            .sink { [weak self, weak window] state, pendingAsset, pendingCandidate in
                guard let self, let window else { return }
                window.title = windowTitle(state: state, pendingAsset: pendingAsset)
                presentPendingWindowIfReady(
                    window,
                    state: state,
                    pendingAsset: pendingAsset,
                    pendingCandidate: pendingCandidate
                )
            }
            .store(in: &observations)

        for name in [NSWindow.didChangeScreenNotification, NSWindow.didChangeBackingPropertiesNotification] {
            NotificationCenter.default.publisher(for: name, object: window)
                .sink { [weak self, weak window] _ in
                    guard let self, let window else { return }
                    updateDisplay(for: window)
                }
                .store(in: &observations)
        }

        NotificationCenter.default.publisher(for: NSWindow.didEndLiveResizeNotification, object: window)
            .sink { [weak self, weak window] _ in
                guard let self, let window else { return }
                presentationGeometry.noteManualResize(of: window)
            }
            .store(in: &observations)

        for name in [NSWindow.didMiniaturizeNotification, NSWindow.willCloseNotification] {
            NotificationCenter.default.publisher(for: name, object: window)
                .sink { [weak self] _ in self?.viewer.suspendPlayback() }
                .store(in: &observations)
        }

        NotificationCenter.default.publisher(for: NSApplication.didHideNotification)
            .sink { [weak self] _ in self?.viewer.suspendPlayback() }
            .store(in: &observations)

        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in
                guard let self,
                      viewer.preferences.folderNavigationMode == .systemAssignments
                else { return }
                viewer.refreshFolderCatalog()
            }
            .store(in: &observations)
    }

    private func observeViewerChrome(in window: NSWindow) {
        viewer.$showsChrome
            .removeDuplicates()
            .sink { [weak self, weak window] isVisible in
                guard let self, let window else { return }
                applyViewerChromeVisibility(isVisible, to: window)
            }
            .store(in: &observations)

        for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
            NotificationCenter.default.publisher(for: name, object: window)
                .sink { [weak self, weak window] _ in
                    guard let self, let window else { return }
                    applyViewerChromeVisibility(viewer.showsChrome, to: window)
                }
                .store(in: &observations)
        }
    }

    private func observeViewerAccessibility() {
        viewer.$state.combineLatest(viewer.$pendingAsset, viewer.$replacementFailure)
            .sink { [weak self, weak viewerHostingView] state, pendingAsset, replacementFailure in
                guard let self, let viewerHostingView else { return }
                applyViewerAccessibility(
                    state: state,
                    pendingAsset: pendingAsset,
                    replacementFailure: replacementFailure,
                    to: viewerHostingView
                )
            }
            .store(in: &observations)
    }

    private func applyViewerChromeVisibility(_ isVisible: Bool, to window: NSWindow) {
        for buttonType in [
            NSWindow.ButtonType.closeButton,
            .miniaturizeButton,
            .zoomButton,
        ] {
            window.standardWindowButton(buttonType)?.isHidden = !isVisible
        }
    }

    private func applyViewerAccessibility(
        state: ViewerModel.State,
        pendingAsset: ImageAsset?,
        replacementFailure: ViewerModel.ReplacementFailure?,
        to view: NSView
    ) {
        let identifier: String
        let label: String
        let value: String?
        if let replacementFailure {
            identifier = "viewer.hotReplacementFailure"
            label = replacementFailure.asset.name
            value = replacementFailure.message
        } else {
            switch state {
            case .empty:
                if let pendingAsset {
                    identifier = "viewer.coldLoading"
                    label = OneViewL10n.string("viewer.loading", pendingAsset.name)
                    value = pendingAsset.name
                } else {
                    identifier = "viewer.empty"
                    label = "OneView"
                    value = nil
                }
            case let .presented(asset, _):
                identifier = "viewer.content"
                label = asset.name
                value = nil
            case let .failed(asset, message):
                identifier = "viewer.coldFailure"
                label = asset.name
                value = message
            }
        }
        view.setAccessibilityRole(.group)
        view.setAccessibilityIdentifier(identifier)
        view.setAccessibilityLabel(label)
        view.setAccessibilityValue(value)
    }

    private func updateDisplay(for window: NSWindow) {
        guard let display = ViewerDisplayContext(window: window) else { return }
        let availableContentSize = window.contentRect(forFrameRect: display.visibleFrame).size
        viewer.updateRenderViewport(size: availableContentSize, backingScale: display.backingScale)
        if case let .presented(asset, presentation) = viewer.state {
            if let sourceGeometry = presentation.capabilities.geometry {
                presentationGeometry.fit(
                    window: window,
                    assetID: asset.id,
                    presentationSessionID: asset.presentationSessionID,
                    browsingSessionID: viewer.browsingSessionID,
                    sourceGeometry: sourceGeometry,
                    display: display
                )
                return
            }
        }
        fit(window: window, state: viewer.state, display: display)
    }

    private func fit(
        window: NSWindow,
        state: ViewerModel.State,
        display: ViewerDisplayContext? = nil,
        force: Bool = false
    ) {
        switch state {
        case .empty:
            presentationGeometry.fitEmpty(window: window, display: display, force: force)
        case let .presented(asset, presentation):
            switch presentation {
            case .text:
                presentationGeometry.fitTextDocument(
                    window: window,
                    assetID: asset.id,
                    presentationSessionID: asset.presentationSessionID,
                    browsingSessionID: viewer.browsingSessionID,
                    display: display,
                    force: force
                )
            case .raster, .pdf, .svg, .systemPreview:
                guard force else { break }
                guard let sourceGeometry = presentation.capabilities.geometry else { break }
                presentationGeometry.fit(
                    window: window,
                    assetID: asset.id,
                    presentationSessionID: asset.presentationSessionID,
                    browsingSessionID: viewer.browsingSessionID,
                    sourceGeometry: sourceGeometry,
                    display: display,
                    force: true
                )
            case .video:
                guard let sourceGeometry = presentation.capabilities.geometry else { break }
                presentationGeometry.fit(
                    window: window,
                    assetID: asset.id,
                    presentationSessionID: asset.presentationSessionID,
                    browsingSessionID: viewer.browsingSessionID,
                    sourceGeometry: sourceGeometry,
                    display: display,
                    force: force
                )
            }
        case let .failed(asset, _):
            presentationGeometry.fitFailure(
                window: window,
                assetID: asset.id,
                presentationSessionID: asset.presentationSessionID,
                browsingSessionID: viewer.browsingSessionID,
                display: display,
                force: force
            )
        }
    }

    private func windowTitle(state: ViewerModel.State, pendingAsset: ImageAsset?) -> String {
        switch state {
        case .empty:
            pendingAsset?.name ?? "OneView"
        case let .presented(asset, _), let .failed(asset, _):
            asset.name
        }
    }
}

private struct ViewerWindowRoot: View {
    let viewer: ViewerModel
    let controls: ViewerControls
    let presentationGeometry: ViewerPresentationGeometryController
    let presentationTraceChannel: PresentationTraceNavigationChannel?

    var body: some View {
        ViewerScreen(
            viewer: viewer,
            controls: controls,
            presentationGeometry: presentationGeometry,
            acceptedPresentationDidMount: { [weak presentationTraceChannel] asset, presentation in
                presentationTraceChannel?.presentationDidMount(
                    asset: asset,
                    presentation: presentation
                )
            }
        )
        .environmentObject(viewer)
        .environmentObject(controls)
    }
}
