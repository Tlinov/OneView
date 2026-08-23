import AppKit
import Combine
import OneView

/// Owns every observation that binds ViewerModel and NSWindow state: title,
/// chrome, accessibility, pending mounting and window/display notifications.
@MainActor
final class ViewerWindowBinding {
    typealias PresentationStateDidChange = (
        ViewerModel.State,
        ImageAsset?,
        PresentationCandidate?
    ) -> Void

    private let viewer: ViewerModel
    private var observations = Set<AnyCancellable>()

    init(
        viewer: ViewerModel,
        window: NSWindow,
        hostingView: NSView,
        mountPending: @escaping (PresentationCandidate?) -> Void,
        stateDidChange: @escaping (ViewerModel.State) -> Void,
        presentationStateDidChange: @escaping PresentationStateDidChange,
        displayDidChange: @escaping () -> Void,
        manualResizeDidEnd: @escaping () -> Void
    ) {
        self.viewer = viewer

        viewer.$pendingCandidate
            .sink(receiveValue: mountPending)
            .store(in: &observations)

        viewer.$state
            .sink(receiveValue: stateDidChange)
            .store(in: &observations)

        viewer.$state.combineLatest(viewer.$pendingAsset, viewer.$pendingCandidate)
            .sink { [weak window] state, pendingAsset, pendingCandidate in
                window?.title = Self.windowTitle(state: state, pendingAsset: pendingAsset)
                presentationStateDidChange(state, pendingAsset, pendingCandidate)
            }
            .store(in: &observations)

        bindWindowNotifications(
            window,
            displayDidChange: displayDidChange,
            manualResizeDidEnd: manualResizeDidEnd
        )
        bindChrome(to: window)
        bindAccessibility(to: hostingView)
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

        for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
            NotificationCenter.default.publisher(for: name, object: window)
                .sink { [weak viewer, weak window] _ in
                    guard let viewer, let window else { return }
                    Self.applyChromeVisibility(viewer.showsChrome, to: window)
                }
                .store(in: &observations)
        }
    }

    private func bindAccessibility(to hostingView: NSView) {
        viewer.$state.combineLatest(viewer.$pendingAsset, viewer.$replacementFailure)
            .sink { [weak hostingView] state, pendingAsset, replacementFailure in
                guard let hostingView else { return }
                Self.applyAccessibility(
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

    private static func windowTitle(
        state: ViewerModel.State,
        pendingAsset: ImageAsset?
    ) -> String {
        switch state {
        case .empty:
            pendingAsset?.name ?? "OneView"
        case let .presented(asset, _), let .failed(asset, _):
            asset.name
        }
    }
}
