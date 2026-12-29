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
        openingCancelled: @escaping () -> Void = {},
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
        viewer.pending.cancelled
            .sink { openingCancelled() }
            .store(in: &observations)

        bindPresentationState(
            mountPending: mountPending,
            stateDidChange: stateDidChange,
            presentationStateDidChange: presentationStateDidChange,
            passwordPromptDidAppear: passwordPromptDidAppear
        )

        viewer.$state.combineLatest(viewer.$presentationHandoff, viewer.pending.$asset)
            .map { state, handoff, pendingAsset -> String in
                let visible = Self.windowState(state, handoff: handoff).asset
                return visible?.name ?? pendingAsset?.name ?? "OneView"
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
        viewer.pending.$candidate
            .sink(receiveValue: mountPending)
            .store(in: &observations)

        viewer.$state
            .sink(receiveValue: stateDidChange)
            .store(in: &observations)

        viewer.$state.combineLatest(
            viewer.pending.$asset,
            viewer.pending.$candidate,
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
            viewer.pending.$asset,
            viewer.$replacementFailure
        )
        .map { state, handoff, pendingAsset, replacementFailure in
            Self.accessibility(
                state: Self.windowState(state, handoff: handoff),
                pendingAsset: pendingAsset,
                replacementFailure: replacementFailure
            )
        }
        .removeDuplicates()
        .sink { [weak hostingView] description in
            guard let hostingView else { return }
            hostingView.setAccessibilityRole(.group)
            hostingView.setAccessibilityIdentifier(description.identifier)
            hostingView.setAccessibilityLabel(description.label)
            hostingView.setAccessibilityValue(description.value)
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
            let alpha: CGFloat = isVisible ? 1 : 0
            let hidden = !isVisible
            for button in buttons {
                if button.alphaValue != alpha { button.alphaValue = alpha }
                if button.isHidden != hidden { button.isHidden = hidden }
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
    /// Keep the accepted file through a replacement. A cold handoff has
    /// no predecessor and already owns the window's title and AX label.
    static func windowState(
        _ state: ViewerModel.State, handoff: ViewerModel.PresentationHandoff?
    ) -> ViewerModel.State {
        guard let previous = handoff?.previousState, previous.asset != nil else { return state }
        return previous
    }

    struct Accessibility: Equatable {
        let identifier: String
        let label: String
        let value: String?
    }

    static func accessibility(
        state: ViewerModel.State,
        pendingAsset: ImageAsset?,
        replacementFailure: ViewerModel.ReplacementFailure?
    ) -> Accessibility {
        if let replacementFailure {
            return Accessibility(
                identifier: "viewer.hotReplacementFailure",
                label: replacementFailure.asset.name, value: replacementFailure.message
            )
        }
        switch state {
        case .empty:
            guard let pendingAsset else {
                return Accessibility(identifier: "viewer.empty", label: "OneView", value: nil)
            }
            return Accessibility(
                identifier: "viewer.coldLoading",
                label: OneViewL10n.string("viewer.loading", pendingAsset.name), value: pendingAsset.name
            )
        case let .presented(asset, _):
            return Accessibility(identifier: "viewer.content", label: asset.name, value: nil)
        case let .failed(asset, message):
            return Accessibility(identifier: "viewer.coldFailure", label: asset.name, value: message)
        }
    }
}
