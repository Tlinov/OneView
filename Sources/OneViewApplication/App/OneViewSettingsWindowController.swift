import AppKit
import OneView
import SwiftUI

@MainActor
final class OneViewSettingsWindowController: NSWindowController, NSWindowDelegate {
    private let associations: DefaultApplicationAssociationService
    private let selection: OneViewSettingsSelection
    private var refreshTask: Task<Void, Never>?

    var selectedTab: OneViewSettingsTab {
        selection.selectedTab
    }

    init(
        preferences: OneViewPreferences,
        associations: DefaultApplicationAssociationService,
        associationsDidChange: @escaping () -> Void
    ) {
        self.associations = associations
        let selection = OneViewSettingsSelection()
        self.selection = selection
        let rootView = OneViewSettingsView(
            preferences: preferences,
            associations: associations,
            selection: selection,
            associationsDidChange: associationsDidChange
        )
        let hostingController = NSHostingController(rootView: rootView)
        let window = NSWindow(contentViewController: hostingController)
        window.title = OneViewL10n.string("settings.window.title")
        window.setAccessibilityTitle(OneViewL10n.string("settings.window.title"))
        window.setAccessibilityIdentifier("settings.window")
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
        updateAccessibilitySelection()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        nil
    }

    func present(tab: OneViewSettingsTab? = nil) {
        if let tab { selection.selectedTab = tab }
        updateAccessibilitySelection()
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

    private func updateAccessibilitySelection() {
        let identifier: String
        let label: String
        switch selection.selectedTab {
        case .viewing:
            identifier = "settings.tab.viewing.content"
            label = OneViewL10n.string("settings.tab.viewing")
        case .files:
            identifier = "settings.tab.files.content"
            label = OneViewL10n.string("settings.tab.files")
        }
        window?.contentView?.setAccessibilityRole(.group)
        window?.contentView?.setAccessibilityIdentifier(identifier)
        window?.contentView?.setAccessibilityLabel(label)
    }
}
