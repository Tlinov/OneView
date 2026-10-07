import AppKit
import Combine

/// Profiling requires the real foreground window. An accepted SwiftUI mount
/// alone does not establish that the native hierarchy was drawn on screen.
@MainActor
final class PresentationTraceWindowExposure {
    private weak var window: NSWindow?
    private var observations = Set<AnyCancellable>()
    private let didChange: () -> Void

    init(didChange: @escaping () -> Void) {
        self.didChange = didChange
    }

    var isExposed: Bool {
        guard let window else { return false }
        return NSApp.isActive && window.isKeyWindow && window.isVisible
            && !window.isMiniaturized && window.occlusionState.contains(.visible)
    }

    func bind(_ window: NSWindow?) {
        observations.removeAll()
        self.window = window
        guard let window else { return }
        for name in [
            NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
            NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
            NSWindow.didDeminiaturizeNotification, NSWindow.willCloseNotification,
        ] {
            NotificationCenter.default.publisher(for: name, object: window)
                .sink { [weak self] _ in self?.didChange() }
                .store(in: &observations)
        }
        for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
            NotificationCenter.default.publisher(for: name, object: NSApp)
                .sink { [weak self] _ in self?.didChange() }
                .store(in: &observations)
        }
        didChange()
    }

    func drawIfExposed() -> Bool {
        guard isExposed, let window else { return false }
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        // This proves a native draw in an exposed window, not a hardware fence.
        return isExposed
    }
}
