import AppKit
import OneView
import SwiftUI

/// Owns the one viewer window, its hidden preparation surface and the moment
/// at which a matching committed presentation may reveal that window.
@MainActor
final class ViewerWindowCoordinator {
    let viewer: ViewerModel
    private let controls: ViewerControls
    private weak var presentationTraceChannel: PresentationTraceNavigationChannel?
    let presentationGeometry: ViewerPresentationGeometryController
    let fitScheduler = ViewerWindowFitScheduler()

    private(set) var window: NSWindow?
    private var preparationHostView: PresentationPreparationHostView?
    private var viewerHostingView: NSHostingView<ViewerWindowRoot>?
    private var binding: ViewerWindowBinding?
    private(set) var windowMaterial: ViewerWindowMaterialController?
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
            present(window)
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
        let windowMaterial = configure(window, contentView: hostingView)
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
                scheduleFitForStateWithoutMount(window: window, state: state)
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
        contentView: NSView
    ) -> ViewerWindowMaterialController {
        let material = ViewerWindowMaterialController(
            size: ViewerPresentationGeometryController.emptyContentSize
        )
        let glassContent = material.contentView
        let preparationHostView = PresentationPreparationHostView(frame: glassContent.bounds)
        preparationHostView.autoresizingMask = [.width, .height]
        glassContent.addSubview(preparationHostView)
        self.preparationHostView = preparationHostView
        contentView.frame = glassContent.bounds
        contentView.autoresizingMask = [.width, .height]
        glassContent.addSubview(contentView)
        window.contentView = material.glassView
        window.setContentSize(ViewerPresentationGeometryController.emptyContentSize)
        window.title = "OneView"
        window.setAccessibilityIdentifier("viewer.window")
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.titleVisibility = .hidden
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

    private func mountPending(_ candidate: PresentationCandidate?) {
        let presentation = candidate?.mountsPendingSurface == true
            ? candidate?.presentation
            : nil
        guard candidate != nil, let presentation else {
            preparationHostView?.mount(nil)
            return
        }
        let reservedHeight = ViewerPresentationGeometryController.reservedHeight(
            shown: viewer.showsChrome, presentation: presentation
        )
        if case let .pdf(pdf) = presentation, let window {
            let viewport = presentationGeometry.preparationContentSize(
                window: window,
                sourceGeometry: pdf.sourceGeometry,
                browsingSessionID: viewer.browsingSessionID,
                reservedHeight: reservedHeight
            )
            preparationHostView?.mount(presentation, viewport: viewport)
            return
        }
        if case let .svg(svg) = presentation, let window {
            let viewport = presentationGeometry.preparationContentSize(
                window: window,
                sourceGeometry: svg.source.sourceGeometry,
                browsingSessionID: viewer.browsingSessionID,
                reservedHeight: reservedHeight
            )
            if let viewport {
                let canvasSize = svg.stageInitialViewport(
                    viewport,
                    backingScale: window.backingScaleFactor
                )
                preparationHostView?.mount(
                    presentation,
                    viewport: canvasSize
                )
                return
            }
        }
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
        fitScheduler.cancel()
        fit(window: window, state: viewer.state, force: true)
        window.contentView?.layoutSubtreeIfNeeded()
        present(window)
    }

    private func present(_ window: NSWindow) {
        if window.isMiniaturized { window.deminiaturize(nil) }
        if presentationTraceChannel != nil {
            // The explicit profiling launch has no Launch Services foreground
            // donor. Qualify its real visible window before measuring frames.
            NSApp.activate(ignoringOtherApps: true)
        } else {
            NSApp.activate()
        }
        window.makeKeyAndOrderFront(nil)
    }

    private func committedAssetID(in state: ViewerModel.State) -> URL? {
        switch state {
        case let .presented(asset, _), let .failed(asset, _):
            asset.id
        case .empty:
            nil
        }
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
