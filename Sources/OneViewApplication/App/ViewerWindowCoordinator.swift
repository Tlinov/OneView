import AppKit
import OneView
import SwiftUI

/// Owns the one viewer window, its hidden preparation surface and the moment
/// at which a matching committed presentation may reveal that window.
@MainActor
final class ViewerWindowCoordinator {
    private let viewer: ViewerModel
    private let controls: ViewerControls
    private weak var presentationTraceChannel: PresentationTraceNavigationChannel?
    private let presentationGeometry: ViewerPresentationGeometryController

    private(set) var window: NSWindow?
    private var preparationHostView: PresentationPreparationHostView?
    private var viewerHostingView: NSHostingView<ViewerWindowRoot>?
    private var binding: ViewerWindowBinding?
    private var pendingPresentationAssetID: URL?
    private var presentationTask: Task<Void, Never>?

    var hasWindow: Bool {
        window != nil
    }

    init(
        viewer: ViewerModel,
        controls: ViewerControls,
        presentationTraceChannel: PresentationTraceNavigationChannel?
    ) {
        self.viewer = viewer
        self.controls = controls
        self.presentationTraceChannel = presentationTraceChannel
        presentationGeometry = ViewerPresentationGeometryController(
            preferences: viewer.preferences
        )
    }

    func viewerWindow() -> NSWindow {
        window ?? makeWindow()
    }

    func presentViewer() {
        pendingPresentationAssetID = nil
        presentationTask?.cancel()
        presentationTask = nil
        let window = viewerWindow()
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

    private func makeWindow() -> NSWindow {
        let size = ViewerPresentationGeometryController.emptyContentSize
        let hostingView = makeViewerHostingView(frame: CGRect(origin: .zero, size: size))
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        configure(window, contentView: hostingView)
        presentationGeometry.attach(to: window)
        self.window = window
        viewerHostingView = hostingView
        binding = ViewerWindowBinding(
            viewer: viewer,
            window: window,
            hostingView: hostingView,
            mountPending: { [weak self] candidate in
                self?.mountPending(candidate)
            },
            stateDidChange: { [weak self, weak window] state in
                guard let self, let window else { return }
                fit(window: window, state: state)
            },
            presentationStateDidChange: { [weak self] state, pendingAsset, pendingCandidate in
                self?.presentPendingWindowIfReady(
                    state: state,
                    pendingAsset: pendingAsset,
                    pendingCandidate: pendingCandidate
                )
            },
            displayDidChange: { [weak self, weak window] in
                guard let self, let window else { return }
                updateDisplay(for: window)
            },
            manualResizeDidEnd: { [weak self, weak window] in
                guard let self, let window else { return }
                presentationGeometry.noteManualResize(of: window)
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
            presentationTraceChannel: presentationTraceChannel
        )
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
    }

    private func mountPending(_ candidate: PresentationCandidate?) {
        let presentation = candidate?.mountsPendingSurface == true
            ? candidate?.presentation
            : nil
        preparationHostView?.mount(presentation)
    }

    private func presentPendingWindowIfReady(
        state: ViewerModel.State,
        pendingAsset: ImageAsset?,
        pendingCandidate: PresentationCandidate?
    ) {
        guard let window,
              let pendingPresentationAssetID,
              committedAssetID(in: state) == pendingPresentationAssetID,
              pendingAsset?.id != pendingPresentationAssetID
        else { return }
        if pendingCandidate?.state == .committed {
            refreshHiddenViewerHost()
            scheduleCommittedPresentation(
                of: pendingPresentationAssetID,
                in: window
            )
            return
        }
        guard pendingCandidate == nil else { return }
        scheduleCommittedPresentation(
            of: pendingPresentationAssetID,
            in: window
        )
    }

    private func scheduleCommittedPresentation(
        of pendingPresentationAssetID: URL,
        in window: NSWindow
    ) {
        presentationTask?.cancel()
        presentationTask = Task { [weak self, weak window] in
            await Task.yield()
            guard let self, let window, !Task.isCancelled,
                  self.pendingPresentationAssetID == pendingPresentationAssetID,
                  committedAssetID(in: viewer.state) == pendingPresentationAssetID,
                  viewer.pendingAsset?.id != pendingPresentationAssetID,
                  viewer.pendingCandidate == nil
            else { return }
            window.contentView?.layoutSubtreeIfNeeded()
            self.pendingPresentationAssetID = nil
            presentationTask = nil
            presentCommitted(window)
        }
    }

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

    private func present(_ window: NSWindow) {
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func committedAssetID(in state: ViewerModel.State) -> URL? {
        switch state {
        case let .presented(asset, _), let .failed(asset, _):
            asset.id
        case .empty:
            nil
        }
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
                guard force, let geometry = presentation.capabilities.geometry else { break }
                presentationGeometry.fit(
                    window: window,
                    assetID: asset.id,
                    presentationSessionID: asset.presentationSessionID,
                    browsingSessionID: viewer.browsingSessionID,
                    sourceGeometry: geometry,
                    display: display,
                    force: true
                )
            case .video:
                guard let geometry = presentation.capabilities.geometry else { break }
                presentationGeometry.fit(
                    window: window,
                    assetID: asset.id,
                    presentationSessionID: asset.presentationSessionID,
                    browsingSessionID: viewer.browsingSessionID,
                    sourceGeometry: geometry,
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
