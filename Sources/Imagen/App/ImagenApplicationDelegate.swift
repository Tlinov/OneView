import AppKit
import Combine
import SwiftUI

@MainActor
final class ImagenApplicationDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let viewer = ViewerModel()
    let controls = ViewerControls()
    private var window: NSWindow?
    private var menuController: ImagenMenuController?
    private var titleObservation: AnyCancellable?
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
        viewer.open(url)
        presentViewer()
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
        let rootView = ViewerScreen()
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
        window.contentViewController = hostingController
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
        window.delegate = self
        window.center()
        self.window = window
        controls.resizeWindow = { [weak window, weak windowSizer] factor in
            guard let window, let windowSizer else { return false }
            return windowSizer.zoom(window: window, factor: factor)
        }

        titleObservation = viewer.$state.sink { [weak self, weak window] state in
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
                self?.controls.fitCanvas()
            }
        }
        return window
    }
}
