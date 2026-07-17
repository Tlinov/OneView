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

    func applicationWillFinishLaunching(_: Notification) {
        let menuController = ImagenMenuController(viewer: viewer, controls: controls)
        self.menuController = menuController
        NSApp.mainMenu = menuController.makeMainMenu()
    }

    func applicationDidFinishLaunching(_: Notification) {
        presentViewer()
    }

    func application(_: NSApplication, open urls: [URL]) {
        guard let url = urls.first else { return }
        presentViewer()
        viewer.open(url)
    }

    func applicationShouldHandleReopen(
        _: NSApplication,
        hasVisibleWindows _: Bool
    ) -> Bool {
        presentViewer()
        return true
    }

    private func presentViewer() {
        let window = window ?? makeWindow()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func makeWindow() -> NSWindow {
        let rootView = ViewerScreen { [weak self] factor in
            guard let self, let window = self.window else { return false }
            return windowSizer.zoom(window: window, factor: factor)
        }
        .environmentObject(viewer)
        .environmentObject(controls)
        .frame(
            minWidth: ViewerWindowSizingPolicy.minimumViewport.width,
            minHeight: ViewerWindowSizingPolicy.minimumViewport.height
        )
        let hostingController = NSHostingController(rootView: rootView)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1180, height: 780),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        configure(window, contentViewController: hostingController)
        observe(window)
        updateDisplay(for: window)
        return window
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
            case let .loading(asset), let .ready(asset, _), let .failed(asset, _): asset.name
            }
            if case let .ready(asset, decoded) = state, let window {
                self?.windowSizer.fit(
                    window: window,
                    assetID: asset.id,
                    imagePixelSize: decoded.sourcePixelSize
                )
            }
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
    }

    private func updateDisplay(for window: NSWindow) {
        guard let display = ViewerDisplayContext(window: window) else { return }
        let availableContentSize = window.contentRect(forFrameRect: display.visibleFrame).size
        viewer.updateRenderViewport(size: availableContentSize, backingScale: display.backingScale)
        if case let .ready(asset, decoded) = viewer.state {
            windowSizer.fit(
                window: window,
                assetID: asset.id,
                imagePixelSize: decoded.sourcePixelSize,
                display: display
            )
        }
    }
}
