import AppKit
import Combine
import SwiftUI

@MainActor
final class ImagenApplicationDelegate: NSObject, NSApplicationDelegate {
    let viewer: ViewerModel
    let controls = ViewerControls()
    private var window: NSWindow?
    private var menuController: ImagenMenuController?
    private var observations = Set<AnyCancellable>()
    private let windowSizer = ViewerWindowSizer()
    private var pendingOpenURLs: [URL] = []
    private var pendingWindowPresentationAssetID: URL?
    private var windowPresentationTask: Task<Void, Never>?
    private var terminationTask: Task<Void, Never>?

    init(viewer: ViewerModel = ViewerModel()) {
        self.viewer = viewer
    }

    func applicationWillFinishLaunching(_: Notification) {
        let menuController = ImagenMenuController(viewer: viewer, controls: controls)
        self.menuController = menuController
        NSApp.mainMenu = menuController.makeMainMenu()
    }

    func applicationDidFinishLaunching(_: Notification) {
        let window = viewerWindow()
        let openedAssetID = openPendingFile()
        requestPresentation(of: window, awaiting: openedAssetID)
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
            sender.reply(toApplicationShouldTerminate: saved)
        }
        return .terminateLater
    }

    private func presentViewer() {
        pendingWindowPresentationAssetID = nil
        windowPresentationTask?.cancel()
        windowPresentationTask = nil
        present(viewerWindow())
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
            if committedAssetID(in: viewer.state) != nil {
                pendingWindowPresentationAssetID = nil
                present(window)
                return
            }
            windowPresentationTask?.cancel()
            windowPresentationTask = nil
            pendingWindowPresentationAssetID = assetID.standardizedFileURL
            presentPendingWindowIfReady(window, state: viewer.state)
        } else if pendingWindowPresentationAssetID == nil {
            present(window)
        }
    }

    private func presentPendingWindowIfReady(_ window: NSWindow, state: ViewerModel.State) {
        guard let pendingWindowPresentationAssetID,
              committedAssetID(in: state) == pendingWindowPresentationAssetID
        else { return }
        windowPresentationTask?.cancel()
        windowPresentationTask = Task { [weak self, weak window] in
            await Task.yield()
            guard let self, let window, !Task.isCancelled,
                  self.pendingWindowPresentationAssetID == pendingWindowPresentationAssetID,
                  committedAssetID(in: viewer.state) == pendingWindowPresentationAssetID
            else { return }
            window.contentView?.layoutSubtreeIfNeeded()
            self.pendingWindowPresentationAssetID = nil
            windowPresentationTask = nil
            present(window)
        }
    }

    private func makeWindow() -> NSWindow {
        let rootView = ViewerScreen(
            viewer: viewer,
            controls: controls,
            resizeMediaWindow: { [weak self] factor in
                guard let self, let window = self.window else { return nil }
                return windowSizer.zoom(window: window, factor: factor)
            },
            scaleTextWindow: { [weak self] magnification in
                guard let self, let window = self.window else { return nil }
                return windowSizer.scaleTextDocument(
                    window: window,
                    magnification: magnification
                )
            },
            fitPresentedImage: { [weak self] assetID, sourceGeometry in
                guard let self, let window = self.window else { return nil }
                return windowSizer.fit(
                    window: window,
                    assetID: assetID,
                    sourceGeometry: sourceGeometry
                )
            }
        )
        .environmentObject(viewer)
        .environmentObject(controls)
        let hostingController = NSHostingController(rootView: rootView)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: ViewerWindowSizer.emptyContentSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        configure(window, contentViewController: hostingController)
        observe(window)
        updateDisplay(for: window)
        return window
    }

    private func openPendingFile() -> URL? {
        guard let first = pendingOpenURLs.first else { return nil }
        let urls = pendingOpenURLs
        pendingOpenURLs = []
        viewer.open(urls)
        for url in urls where url.isFileURL {
            RecentDocumentsStore.shared.note(url)
        }
        return first.standardizedFileURL
    }

    private func committedAssetID(in state: ViewerModel.State) -> URL? {
        switch state {
        case let .ready(asset, _), let .video(asset, _), let .text(asset, _),
             let .failed(asset, _):
            asset.id
        case .empty:
            nil
        }
    }

    private func configure(_ window: NSWindow, contentViewController: NSViewController) {
        window.contentViewController = contentViewController
        window.title = "Imagen"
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
        viewer.$state.sink { [weak self, weak window] state in
            guard let self, let window else { return }
            fit(window: window, state: state)
            presentPendingWindowIfReady(window, state: state)
        }
        .store(in: &observations)

        viewer.$state.combineLatest(viewer.$pendingAsset)
            .sink { [weak self, weak window] state, pendingAsset in
                guard let self, let window else { return }
                window.title = windowTitle(state: state, pendingAsset: pendingAsset)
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

        for name in [NSWindow.didMiniaturizeNotification, NSWindow.willCloseNotification] {
            NotificationCenter.default.publisher(for: name, object: window)
                .sink { [weak self] _ in self?.viewer.suspendPlayback() }
                .store(in: &observations)
        }

        NotificationCenter.default.publisher(for: NSApplication.didHideNotification)
            .sink { [weak self] _ in self?.viewer.suspendPlayback() }
            .store(in: &observations)
    }

    private func updateDisplay(for window: NSWindow) {
        guard let display = ViewerDisplayContext(window: window) else { return }
        let availableContentSize = window.contentRect(forFrameRect: display.visibleFrame).size
        viewer.updateRenderViewport(size: availableContentSize, backingScale: display.backingScale)
        if case let .ready(asset, decoded) = viewer.state {
            windowSizer.fit(
                window: window,
                assetID: asset.id,
                sourceGeometry: decoded.sourceGeometry,
                display: display
            )
            return
        }
        fit(window: window, state: viewer.state, display: display)
    }

    private func fit(
        window: NSWindow,
        state: ViewerModel.State,
        display: ViewerDisplayContext? = nil
    ) {
        switch state {
        case .empty:
            windowSizer.fitEmpty(window: window, display: display)
        case .ready:
            break
        case let .video(asset, playback):
            windowSizer.fit(
                window: window,
                assetID: asset.id,
                sourceGeometry: .pixels(playback.pixelSize),
                display: display
            )
        case let .text(asset, _):
            windowSizer.fitTextDocument(window: window, assetID: asset.id, display: display)
        case .failed:
            break
        }
    }

    private func windowTitle(state: ViewerModel.State, pendingAsset: ImageAsset?) -> String {
        switch state {
        case .empty:
            pendingAsset?.name ?? "Imagen"
        case let .ready(asset, _), let .video(asset, _), let .text(asset, _),
             let .failed(asset, _):
            asset.name
        }
    }
}
