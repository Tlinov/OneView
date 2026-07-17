import AppKit
import Combine
import SwiftUI

@MainActor
final class ImagenApplicationDelegate: NSObject, NSApplicationDelegate {
    let viewer = ViewerModel()
    let controls = ViewerControls()
    private var window: NSWindow?
    private var menuController: ImagenMenuController?
    private var observations = Set<AnyCancellable>()
    private let windowSizer = ViewerWindowSizer()
    private var hasFinishedLaunching = false
    private var viewerSurfaceReady = false
    private var pendingOpenURL: URL?
    private var pendingOpenScheduled = false
    private var terminationTask: Task<Void, Never>?

    func applicationWillFinishLaunching(_: Notification) {
        let menuController = ImagenMenuController(viewer: viewer, controls: controls)
        self.menuController = menuController
        NSApp.mainMenu = menuController.makeMainMenu()
    }

    func applicationDidFinishLaunching(_: Notification) {
        presentViewer()
        hasFinishedLaunching = true
        schedulePendingFileOpenIfReady()
    }

    func application(_: NSApplication, open urls: [URL]) {
        guard let url = urls.first else { return }
        pendingOpenURL = url
        guard hasFinishedLaunching else { return }
        presentViewer()
        schedulePendingFileOpenIfReady()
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
        let window = window ?? makeWindow()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func makeWindow() -> NSWindow {
        let rootView = ViewerScreen(
            viewer: viewer,
            controls: controls,
            resizeWindow: { [weak self] factor in
                guard let self, let window = self.window else { return false }
                return windowSizer.zoom(window: window, factor: factor)
            },
            didAppear: { [weak self] in
                guard let self else { return }
                viewerSurfaceReady = true
                schedulePendingFileOpenIfReady()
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

    private func schedulePendingFileOpenIfReady() {
        guard hasFinishedLaunching,
              viewerSurfaceReady,
              pendingOpenURL != nil,
              !pendingOpenScheduled
        else { return }

        pendingOpenScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            pendingOpenScheduled = false
            guard let url = pendingOpenURL else { return }
            pendingOpenURL = nil
            viewer.open(url)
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
            window?.title = switch state {
            case .empty: "Imagen"
            case let .loading(asset), let .ready(asset, _), let .video(asset, _),
                 let .text(asset, _), let .failed(asset, _): asset.name
            }
            guard let window else { return }
            self?.fit(window: window, state: state)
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
        case let .ready(asset, decoded):
            windowSizer.fit(
                window: window,
                presentationID: MediaPresentationID(asset: asset, decoded: decoded),
                sourceGeometry: decoded.sourceGeometry,
                display: display
            )
        case let .video(asset, playback):
            windowSizer.fit(
                window: window,
                presentationID: MediaPresentationID(asset: asset),
                sourceGeometry: .pixels(playback.pixelSize),
                display: display
            )
        case let .text(asset, _):
            windowSizer.fitTextDocument(window: window, assetID: asset.id, display: display)
        default:
            break
        }
    }
}
