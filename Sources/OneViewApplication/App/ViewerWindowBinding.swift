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
    private let edgeChromeTracker: ViewerEdgeChromeTracker
    private weak var windowMaterial: ViewerWindowMaterialController?
    private var observations = Set<AnyCancellable>()
    private var closingWindowTask: Task<Void, Never>?
    private var windowButtonsAnimationRevision: UInt64 = 0

    init(
        viewer: ViewerModel,
        window: NSWindow,
        windowMaterial: ViewerWindowMaterialController,
        hostingView: NSView?,
        mountPending: @escaping (PresentationCandidate?) -> Void,
        stateDidChange: @escaping (ViewerModel.State) -> Void,
        presentationStateDidChange: @escaping PresentationStateDidChange,
        passwordPromptDidAppear: @escaping () -> Void = {},
        displayDidChange: @escaping () -> Void,
        manualResizeDidEnd: @escaping () -> Void,
        windowDidBecomeActive: @escaping () -> Void = {},
        windowDidClose: @escaping () -> Void = {}
    ) {
        self.viewer = viewer
        fileNavigationInput = ViewerFileNavigationInput(window: window, viewer: viewer)
        edgeChromeTracker = ViewerEdgeChromeTracker(window: window, viewer: viewer)
        self.windowMaterial = windowMaterial
        super.init()
        window.delegate = self

        bindPresentationState(
            mountPending: mountPending,
            stateDidChange: stateDidChange,
            presentationStateDidChange: presentationStateDidChange,
            passwordPromptDidAppear: passwordPromptDidAppear
        )

        viewer.$state.combineLatest(viewer.$presentationHandoff, viewer.$pendingAsset)
            .map { [weak viewer] state, handoff, pendingAsset in
                Self.windowTitle(
                    visibleContext: viewer?.visibleFileContext(
                        state: state,
                        presentationHandoff: handoff
                    ),
                    state: state,
                    pendingAsset: pendingAsset
                )
            }
            .removeDuplicates()
            .sink { [weak window] title in
                if window?.title != title { window?.title = title }
            }
            .store(in: &observations)

        bindWindowNotifications(
            window,
            displayDidChange: displayDidChange,
            manualResizeDidEnd: manualResizeDidEnd,
            windowDidBecomeActive: windowDidBecomeActive,
            windowDidClose: windowDidClose
        )
        bindChrome(to: window)
        bindFullScreen(to: window, material: windowMaterial)
        if let hostingView { bindAccessibility(to: hostingView) }
    }

    private func bindPresentationState(
        mountPending: @escaping (PresentationCandidate?) -> Void,
        stateDidChange: @escaping (ViewerModel.State) -> Void,
        presentationStateDidChange: @escaping PresentationStateDidChange,
        passwordPromptDidAppear: @escaping () -> Void
    ) {
        viewer.$pendingCandidate
            .sink(receiveValue: mountPending)
            .store(in: &observations)

        viewer.$state
            .sink(receiveValue: stateDidChange)
            .store(in: &observations)

        viewer.$state.combineLatest(
            viewer.$pendingAsset,
            viewer.$pendingCandidate,
            viewer.$replacementFailure
        )
        .sink { state, pendingAsset, pendingCandidate, _ in
            presentationStateDidChange(state, pendingAsset, pendingCandidate)
        }
        .store(in: &observations)

        viewer.pdfPasswordPrompt.$fileName
            .compactMap(\.self)
            .sink { _ in passwordPromptDidAppear() }
            .store(in: &observations)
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
        manualResizeDidEnd: @escaping () -> Void,
        windowDidBecomeActive: @escaping () -> Void,
        windowDidClose: @escaping () -> Void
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
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification] {
            NotificationCenter.default.publisher(for: name, object: window)
                .sink { _ in windowDidBecomeActive() }
                .store(in: &observations)
        }
        NotificationCenter.default.publisher(for: NSWindow.didMiniaturizeNotification, object: window)
            .sink { [weak viewer] _ in viewer?.suspendPlayback() }
            .store(in: &observations)
        NotificationCenter.default.publisher(for: NSWindow.willCloseNotification, object: window)
            .sink { [weak viewer] _ in
                viewer?.suspendPlayback()
                windowDidClose()
            }
            .store(in: &observations)
    }

    private func bindChrome(to window: NSWindow) {
        applyWindowButtonsVisibility(viewer.showsWindowButtons, to: window, animated: false)
        viewer.$state
            .combineLatest(viewer.$presentationHandoff, viewer.$chromeState)
            .map { state, handoff, chromeState in
                chromeState.showsWindowButtons(for: handoff?.previousState ?? state)
            }
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self, weak window] isVisible in
                guard let self, let window else { return }
                let shouldAnimate = window.isVisible
                    && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                applyWindowButtonsVisibility(isVisible, to: window, animated: shouldAnimate)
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
        applyWindowButtonsVisibility(viewer.showsWindowButtons, to: window, animated: false)
    }

    func bindAccessibility(to hostingView: NSView) {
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

    private func applyWindowButtonsVisibility(
        _ isVisible: Bool,
        to window: NSWindow,
        animated: Bool
    ) {
        windowButtonsAnimationRevision &+= 1
        let revision = windowButtonsAnimationRevision
        let buttons = [
            NSWindow.ButtonType.closeButton,
            .miniaturizeButton,
            .zoomButton,
        ].compactMap(window.standardWindowButton)
        guard animated else {
            for button in buttons {
                button.alphaValue = isVisible ? 1 : 0
                button.isHidden = !isVisible
            }
            return
        }
        if isVisible {
            for button in buttons {
                button.isHidden = false
            }
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            for button in buttons {
                button.animator().alphaValue = isVisible ? 1 : 0
            }
        } completionHandler: { [weak self, weak window] in
            MainActor.assumeIsolated {
                guard let self, let window,
                      self.windowButtonsAnimationRevision == revision,
                      !isVisible
                else { return }
                for buttonType in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                    window.standardWindowButton(buttonType)?.isHidden = true
                }
            }
        }
    }
}

private extension ViewerWindowBinding {
    static func applyAccessibility(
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

    static func windowTitle(
        visibleContext: ViewerModel.VisibleFileContext?,
        state: ViewerModel.State,
        pendingAsset: ImageAsset?
    ) -> String {
        if let visibleContext {
            return visibleContext.asset.name
        }
        return switch state {
        case .empty:
            pendingAsset?.name ?? "OneView"
        case let .presented(asset, _), let .failed(asset, _):
            asset.name
        }
    }
}
