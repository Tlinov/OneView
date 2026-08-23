import AppKit
import SwiftUI

@MainActor
final class OneViewSettingsWindowController: NSWindowController, NSWindowDelegate {
    private let associations: DefaultApplicationAssociationService
    private var refreshTask: Task<Void, Never>?

    init(
        preferences: OneViewPreferences,
        associations: DefaultApplicationAssociationService,
        associationsDidChange: @escaping () -> Void
    ) {
        self.associations = associations
        let rootView = OneViewSettingsView(
            preferences: preferences,
            associations: associations,
            associationsDidChange: associationsDidChange
        )
        let hostingController = NSHostingController(rootView: rootView)
        let window = NSWindow(contentViewController: hostingController)
        window.title = OneViewL10n.string("settings.window.title")
        window.setAccessibilityTitle(OneViewL10n.string("settings.window.title"))
        window.styleMask = [.titled, .closable]
        window.toolbarStyle = .preference
        window.tabbingMode = .disallowed
        window.isMovableByWindowBackground = true
        window.isRestorable = false
        window.isReleasedWhenClosed = false
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true
        window.setContentSize(OneViewSettingsView.contentSize)
        window.center()
        super.init(window: window)
        window.delegate = self
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        nil
    }

    func present() {
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        refreshAssociationStates()
    }

    func windowDidBecomeKey(_: Notification) {
        refreshAssociationStates()
    }

    private func refreshAssociationStates() {
        guard refreshTask == nil else { return }
        refreshTask = Task { [weak self, associations] in
            await associations.refreshAll()
            guard let self, !Task.isCancelled else { return }
            refreshTask = nil
        }
    }
}
