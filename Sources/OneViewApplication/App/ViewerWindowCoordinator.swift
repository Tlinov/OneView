import AppKit
import Combine
import OneView
import SwiftUI

/// Owns the one viewer window, its hidden preparation surface and the moment
/// at which a matching committed presentation may reveal that window.
@MainActor
final class ViewerWindowCoordinator {
    let viewer: ViewerModel
    let controls: ViewerControls
    private weak var presentationTraceChannel: PresentationTraceNavigationChannel?
    private let presentWindow: (@MainActor (NSWindow) -> Void)?
    let presentationGeometry: ViewerPresentationGeometryController
    let fitScheduler = ViewerWindowFitScheduler()
    var textModeObservation: AnyCancellable?

    private(set) var window: NSWindow?
    var preparationHostView: PresentationPreparationHostView?
    private var viewerHostingView: NSHostingView<ViewerWindowRoot>?
    private var binding: ViewerWindowBinding?
    private(set) var windowMaterial: ViewerWindowMaterialController?
    var pendingPresentationAssetID: URL?
    var presentationTask: Task<Void, Never>?
    var windowDidBecomeActive: (@MainActor (ViewerWindowCoordinator) -> Void)?
    var windowDidClose: (@MainActor (ViewerWindowCoordinator) -> Void)?

    var hasWindow: Bool {
        window != nil
    }

    init(
        viewer: ViewerModel,
        controls: ViewerControls,
        presentationTraceChannel: PresentationTraceNavigationChannel?,
        presentWindow: (@MainActor (NSWindow) -> Void)? = nil
    ) {
        self.viewer = viewer
        self.controls = controls
        self.presentationTraceChannel = presentationTraceChannel
        self.presentWindow = presentWindow
        presentationGeometry = ViewerPresentationGeometryController(
            preferences: viewer.preferences
        )
    }

    func viewerWindow(prepareToOpen: Bool = false) -> NSWindow {
        window ?? makeWindow(prepareToOpen: prepareToOpen)
    }

    func presentViewer() {
        pendingPresentationAssetID = nil
        presentationTask?.cancel()
        presentationTask = nil
        let window = viewerWindow()
        if !window.isVisible {
            refreshHiddenViewerHost()
        }
        let frame = window.frame
        present(window)
        window.setFrame(frame, display: true)
    }

    func requestPresentation(awaiting assetID: URL? = nil) {
        let window = viewerWindow()
        guard !window.isVisible else {
            pendingPresentationAssetID = nil
            presentationTask?.cancel()
            presentationTask = nil
            present(window)
            return
        }
        if let assetID {
            let normalizedAssetID = assetID.standardizedFileURL
            let isCommitted = committedAssetID(in: viewer.state) == normalizedAssetID
                && viewer.pendingAsset?.id != normalizedAssetID
                && viewer.pendingCandidate == nil
            if isCommitted {
                pendingPresentationAssetID = nil
                presentCommitted(window)
                return
            }
            presentationTask?.cancel()
            presentationTask = nil
            pendingPresentationAssetID = normalizedAssetID
            presentPendingWindowIfReady(
                state: viewer.state,
                pendingAsset: viewer.pendingAsset,
                pendingCandidate: viewer.pendingCandidate
            )
        } else if pendingPresentationAssetID == nil {
            presentCommitted(window)
        }
    }

    private func makeWindow(prepareToOpen: Bool) -> NSWindow {
        let size = ViewerPresentationGeometryController.emptyContentSize
        let hostingView = prepareToOpen ? nil : makeViewerHostingView(frame: CGRect(origin: .zero, size: size))
        let window = ViewerWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            // Staging needs a view hierarchy and display scale, but no
            // WindowServer surface until the committed window is ordered.
            defer: prepareToOpen
        )
        let windowMaterial = configure(window, contentView: hostingView, prepareToOpen: prepareToOpen)
        presentationGeometry.attach(to: window)
        self.window = window
        presentationTraceChannel?.bindWindow(window)
        self.windowMaterial = windowMaterial
        viewerHostingView = hostingView
        binding = ViewerWindowBinding(
            viewer: viewer,
            window: window,
            windowMaterial: windowMaterial,
            hostingView: hostingView,
            mountPending: { [weak self] candidate in
                self?.mountPending(candidate)
            },
            stateDidChange: { [weak self, weak window] state in
                guard let self, let window else { return }
                observeWindowGeometry(window: window, state: state)
            },
            presentationStateDidChange: { [weak self] state, pendingAsset, pendingCandidate in
                self?.presentPendingWindowIfReady(
                    state: state,
                    pendingAsset: pendingAsset,
                    pendingCandidate: pendingCandidate
                )
            },
            passwordPromptDidAppear: { [weak self] in
                self?.presentPendingPasswordPrompt()
            },
            displayDidChange: { [weak self, weak window] in
                guard let self, let window else { return }
                updateDisplay(for: window)
            },
            manualResizeDidEnd: { [weak self, weak window] in
                guard let self, let window else { return }
                presentationGeometry.noteManualResize(of: window)
            },
            windowDidBecomeActive: { [weak self] in
                guard let self else { return }
                windowDidBecomeActive?(self)
            },
            windowDidClose: { [weak self] in
                self?.handleWindowClosed()
            }
        )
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
            acceptedPresentationDidMount: { [weak self, weak presentationTraceChannel] asset, presentation in
                self?.scheduleFitAfterMount(asset: asset, presentation: presentation)
                presentationTraceChannel?.presentationDidMount(
                    asset: asset,
                    presentation: presentation
                )
            }
        )
    }

    private func configure(
        _ window: NSWindow,
        contentView: NSView?,
        prepareToOpen: Bool
    ) -> ViewerWindowMaterialController {
        let material = ViewerWindowMaterialController(
            size: ViewerPresentationGeometryController.emptyContentSize
        )
        let glassContent = material.contentView
        let preparationHostView = PresentationPreparationHostView(frame: glassContent.bounds)
        preparationHostView.autoresizingMask = [.width, .height]
        glassContent.addSubview(preparationHostView)
        self.preparationHostView = preparationHostView
        contentView?.frame = glassContent.bounds
        contentView?.autoresizingMask = [.width, .height]
        if prepareToOpen {
            // Keep the staging surface at its real window size, but skip layout
            // of an empty viewer. The first handoff still needs a mount receipt.
            viewer.requirePresentationMountReceipts()
        } else if let contentView {
            glassContent.addSubview(contentView)
        }
        window.contentView = material.glassView
        // ViewerWindowBinding supplies the initial title and all updates.
        window.titleVisibility = .hidden
        window.setAccessibilityIdentifier("viewer.window")
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.isMovableByWindowBackground = true
        window.isRestorable = false
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.tabbingMode = .disallowed
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.center()
        return material
    }

    private func presentPendingWindowIfReady(
        state: ViewerModel.State,
        pendingAsset: ImageAsset?,
        pendingCandidate: PresentationCandidate?
    ) {
        guard let window, let pendingPresentationAssetID else { return }
        let replacementFailed = viewer.replacementFailure?.asset.id == pendingPresentationAssetID
            && pendingAsset == nil
            && pendingCandidate == nil
        if replacementFailed {
            self.pendingPresentationAssetID = nil
            presentationTask?.cancel()
            presentationTask = nil
            if !window.isVisible { refreshHiddenViewerHost() }
            present(window)
            return
        }
        guard committedAssetID(in: state) == pendingPresentationAssetID,
              pendingAsset?.id != pendingPresentationAssetID
        else { return }
        if pendingCandidate?.state == .committed {
            // Lay out a new host once at the committed size. The host takes
            // the staged canvas and its receipt clears pendingCandidate.
            if viewerHostingView == nil, case .presented(_, .svg) = state {
                fit(window: window, state: state, force: true)
            }
            refreshHiddenViewerHost()
            return
        }
        guard pendingCandidate == nil else { return }
        if !window.isVisible, case .failed = state {
            refreshHiddenViewerHost()
        }
        scheduleCommittedPresentation(
            of: pendingPresentationAssetID,
            in: window
        )
    }

    private func presentPendingPasswordPrompt() {
        guard let window, !window.isVisible, pendingPresentationAssetID != nil else { return }
        pendingPresentationAssetID = nil
        presentationTask?.cancel()
        presentationTask = nil
        refreshHiddenViewerHost()
        present(window)
    }

    private func scheduleCommittedPresentation(
        of pendingPresentationAssetID: URL,
        in window: NSWindow
    ) {
        presentationTask?.cancel()
        // Combine delivers pendingCandidate from willSet. One main-actor
        // turn is enough to observe the accepted state after publication.
        presentationTask = Task { [weak self, weak window] in
            guard let self, let window, !Task.isCancelled,
                  self.pendingPresentationAssetID == pendingPresentationAssetID,
                  committedAssetID(in: viewer.state) == pendingPresentationAssetID,
                  viewer.pendingAsset?.id != pendingPresentationAssetID,
                  viewer.pendingCandidate == nil
            else { return }
            self.pendingPresentationAssetID = nil
            presentationTask = nil
            presentCommitted(window)
        }
    }

    private func attachHiddenHostIfNeeded() {
        guard viewerHostingView?.superview == nil, let container = windowMaterial?.contentView else { return }
        let host: NSHostingView<ViewerWindowRoot>
        if let viewerHostingView {
            host = viewerHostingView
        } else {
            host = makeViewerHostingView(frame: container.bounds)
            viewerHostingView = host
            binding?.bindAccessibility(to: host)
        }
        host.frame = container.bounds
        container.addSubview(host)
    }

    private func refreshHiddenViewerHost() {
        viewerHostingView?.rootView = makeViewerRootView()
        attachHiddenHostIfNeeded()
        viewerHostingView?.layoutSubtreeIfNeeded()
    }

    private func presentCommitted(_ window: NSWindow) {
        attachHiddenHostIfNeeded()
        fitScheduler.cancel()
        fit(window: window, state: viewer.state, force: true)
        window.contentView?.layoutSubtreeIfNeeded()
        present(window)
    }

    private func present(_ window: NSWindow) {
        if window.isMiniaturized { window.deminiaturize(nil) }
        if let presentWindow {
            presentWindow(window)
        } else {
            orderFront(window)
        }
        windowDidBecomeActive?(self)
    }

    private func orderFront(_ window: NSWindow) {
        if presentationTraceChannel != nil {
            // The explicit profiling launch has no Launch Services foreground
            // donor. Qualify its real visible window before measuring frames.
            NSApp.activate(ignoringOtherApps: true)
        } else {
            NSApp.activate()
        }
        window.makeKeyAndOrderFront(nil)
    }
}

private struct ViewerWindowRoot: View {
    let viewer: ViewerModel
    let controls: ViewerControls
    let presentationGeometry: ViewerPresentationGeometryController
    let acceptedPresentationDidMount: (ImageAsset, PreparedPresentation) -> Void

    var body: some View {
        ViewerScreen(
            viewer: viewer,
            controls: controls,
            presentationGeometry: presentationGeometry,
            acceptedPresentationDidMount: acceptedPresentationDidMount
        )
        .environmentObject(viewer)
        .environmentObject(controls)
    }
}

/// Keeps standard window keyboard commands (`⌘W`, `⌘M`, zoom) working while
/// traffic lights are hidden in seamless content-first mode.
final class ViewerWindow: NSWindow {
    override func performClose(_ sender: Any?) {
        guard styleMask.contains(.closable) else {
            super.performClose(sender)
            return
        }
        if isButtonHidden(.closeButton) {
            if delegate?.windowShouldClose?(self) ?? true {
                close()
            }
            return
        }
        super.performClose(sender)
    }

    override func performMiniaturize(_ sender: Any?) {
        guard styleMask.contains(.miniaturizable) else {
            super.performMiniaturize(sender)
            return
        }
        if isButtonHidden(.miniaturizeButton) {
            miniaturize(sender)
            return
        }
        super.performMiniaturize(sender)
    }

    override func performZoom(_ sender: Any?) {
        guard styleMask.contains(.resizable) else {
            super.performZoom(sender)
            return
        }
        if isButtonHidden(.zoomButton) {
            zoom(sender)
            return
        }
        super.performZoom(sender)
    }

    private func isButtonHidden(_ type: NSWindow.ButtonType) -> Bool {
        guard let button = standardWindowButton(type) else { return true }
        return button.isHidden || button.alphaValue == 0
    }
}
