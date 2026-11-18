import AppKit
import Combine
import OneView

/// Owns every observation that binds ViewerModel and NSWindow state: title,
/// chrome, accessibility, pending mounting and window/display notifications.
@MainActor
final class ViewerWindowBinding: NSObject, NSWindowDelegate {
    typealias PresentationStateDidChange = (
        ViewerModel.State,
        ImageAsset?,
        PresentationCandidate?
    ) -> Void

    private let viewer: ViewerModel
    private let fileNavigationInput: ViewerFileNavigationInput
    private weak var windowMaterial: ViewerWindowMaterialController?
    private var observations = Set<AnyCancellable>()
    private var closingWindowTask: Task<Void, Never>?

    init(
        viewer: ViewerModel,
        window: NSWindow,
        windowMaterial: ViewerWindowMaterialController,
        hostingView: NSView,
        mountPending: @escaping (PresentationCandidate?) -> Void,
        stateDidChange: @escaping (ViewerModel.State) -> Void,
        presentationStateDidChange: @escaping PresentationStateDidChange,
        displayDidChange: @escaping () -> Void,
        manualResizeDidEnd: @escaping () -> Void
    ) {
        self.viewer = viewer
        fileNavigationInput = ViewerFileNavigationInput(window: window, viewer: viewer)
        self.windowMaterial = windowMaterial
        super.init()
        window.delegate = self

        viewer.$pendingCandidate
            .sink(receiveValue: mountPending)
            .store(in: &observations)

        viewer.$state
            .sink(receiveValue: stateDidChange)
            .store(in: &observations)

        viewer.$state.combineLatest(viewer.$pendingAsset, viewer.$pendingCandidate)
            .sink { state, pendingAsset, pendingCandidate in
                presentationStateDidChange(state, pendingAsset, pendingCandidate)
            }
            .store(in: &observations)

        viewer.$state.combineLatest(viewer.$presentationHandoff, viewer.$pendingAsset)
            .sink { [weak viewer, weak window] state, handoff, pendingAsset in
                window?.title = Self.windowTitle(
                    visibleContext: viewer?.visibleFileContext(
                        state: state,
                        presentationHandoff: handoff
                    ),
                    state: state,
                    pendingAsset: pendingAsset
                )
            }
            .store(in: &observations)

        bindWindowNotifications(
            window,
            displayDidChange: displayDidChange,
            manualResizeDidEnd: manualResizeDidEnd
        )
        bindChrome(to: window)
        bindFullScreen(to: window, material: windowMaterial)
        bindAccessibility(to: hostingView)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard viewer.requiresTerminationPreparation else { return true }
        guard closingWindowTask == nil else { return false }
        closingWindowTask = Task { [weak self, weak sender] in
            guard let self else { return }
            defer { closingWindowTask = nil }
            guard let sender, await viewer.prepareForTermination(in: sender) else { return }
            viewer.finishClosingTextDocument()
            sender.close()
        }
        return false
    }

    func windowDidFailToEnterFullScreen(_ window: NSWindow) {
        windowMaterial?.didFailToEnterFullScreen()
        if case let .presented(_, .pdf(presentation)) = viewer.state {
            presentation.finishFullScreenResize(in: window)
        }
    }

    func windowDidFailToExitFullScreen(_ window: NSWindow) {
        windowMaterial?.didFailToExitFullScreen()
        if case let .presented(_, .pdf(presentation)) = viewer.state {
            presentation.finishFullScreenResize(in: window)
        }
    }

    private func bindWindowNotifications(
        _ window: NSWindow,
        displayDidChange: @escaping () -> Void,
        manualResizeDidEnd: @escaping () -> Void
    ) {
        for name in [NSWindow.didChangeScreenNotification, NSWindow.didChangeBackingPropertiesNotification] {
            NotificationCenter.default.publisher(for: name, object: window)
                .sink { _ in displayDidChange() }
                .store(in: &observations)
        }
        NotificationCenter.default.publisher(for: NSWindow.didEndLiveResizeNotification, object: window)
            .sink { _ in manualResizeDidEnd() }
            .store(in: &observations)
        NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification, object: window)
            .sink { [weak viewer] _ in
                if viewer?.currentTextPresentation != nil { displayDidChange() }
            }
            .store(in: &observations)
        for name in [NSWindow.didMiniaturizeNotification, NSWindow.willCloseNotification] {
            NotificationCenter.default.publisher(for: name, object: window)
                .sink { [weak viewer] _ in viewer?.suspendPlayback() }
                .store(in: &observations)
        }
    }

    private func bindChrome(to window: NSWindow) {
        viewer.$showsChrome
            .removeDuplicates()
            .sink { [weak window] isVisible in
                guard let window else { return }
                Self.applyChromeVisibility(isVisible, to: window)
            }
            .store(in: &observations)
    }

    private func bindFullScreen(
        to window: NSWindow,
        material: ViewerWindowMaterialController
    ) {
        NotificationCenter.default.publisher(for: NSWindow.willEnterFullScreenNotification, object: window)
            .sink { [weak material] _ in material?.willEnterFullScreen() }
            .store(in: &observations)

        NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification, object: window)
            .sink { [weak self, weak window, weak material] _ in
                material?.didEnterFullScreen()
                self?.restoreChrome(on: window)
            }
            .store(in: &observations)

        NotificationCenter.default.publisher(for: NSWindow.willExitFullScreenNotification, object: window)
            .sink { [weak material] _ in material?.willExitFullScreen() }
            .store(in: &observations)

        NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification, object: window)
            .sink { [weak self, weak window, weak material] _ in
                material?.didExitFullScreen()
                self?.restoreChrome(on: window)
            }
            .store(in: &observations)
    }

    private func restoreChrome(on window: NSWindow?) {
        guard let window else { return }
        Self.applyChromeVisibility(viewer.showsChrome, to: window)
    }

    private func bindAccessibility(to hostingView: NSView) {
        viewer.$state.combineLatest(
            viewer.$presentationHandoff,
            viewer.$pendingAsset,
            viewer.$replacementFailure
        )
        .sink { [weak viewer, weak hostingView] state, handoff, pendingAsset, replacementFailure in
            guard let hostingView else { return }
            Self.applyAccessibility(
                visibleContext: viewer?.visibleFileContext(
                    state: state,
                    presentationHandoff: handoff
                ),
                state: state,
                pendingAsset: pendingAsset,
                replacementFailure: replacementFailure,
                to: hostingView
            )
        }
        .store(in: &observations)
    }

    private static func applyChromeVisibility(_ isVisible: Bool, to window: NSWindow) {
        for buttonType in [
            NSWindow.ButtonType.closeButton,
            .miniaturizeButton,
            .zoomButton,
        ] {
            window.standardWindowButton(buttonType)?.isHidden = !isVisible
        }
    }

    private static func applyAccessibility(
        visibleContext: ViewerModel.VisibleFileContext?,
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
        } else if let visibleContext {
            switch state {
            case let .failed(_, message):
                identifier = "viewer.coldFailure"
                label = visibleContext.asset.name
                value = message
            case .empty, .presented:
                identifier = "viewer.content"
                label = visibleContext.asset.name
                value = nil
            }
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

    private static func windowTitle(
        visibleContext: ViewerModel.VisibleFileContext?,
        state: ViewerModel.State,
        pendingAsset: ImageAsset?
    ) -> String {
        if let visibleContext { return visibleContext.asset.name }
        return switch state {
        case .empty:
            pendingAsset?.name ?? "OneView"
        case let .presented(asset, _), let .failed(asset, _):
            asset.name
        }
    }
}
