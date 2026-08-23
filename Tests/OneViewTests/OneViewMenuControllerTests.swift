import AppKit
@testable import OneView
import Testing

@MainActor
struct OneViewMenuControllerTests {
    @Test func mainMenuContainsNativeEditMenu() throws {
        let menu = makeMainMenu()
        let editItem = try #require(menu.item(withTitle: OneViewL10n.string("menu.edit")))
        let editMenu = try #require(editItem.submenu)

        #expect(editMenu.item(withTitle: OneViewL10n.string("menu.edit.undo")) != nil)
        #expect(editMenu.item(withTitle: OneViewL10n.string("menu.edit.redo")) != nil)
        #expect(editMenu.item(withTitle: OneViewL10n.string("menu.edit.cut")) != nil)
        #expect(editMenu.item(withTitle: OneViewL10n.string("menu.edit.copy")) != nil)
        #expect(editMenu.item(withTitle: OneViewL10n.string("menu.edit.paste")) != nil)
        #expect(editMenu.item(withTitle: OneViewL10n.string("menu.edit.select_all")) != nil)
    }

    @Test func settingsUsesTheStandardShortcutAndOnePresentationOwner() throws {
        var presentationCount = 0
        let controller = OneViewMenuController(
            viewer: ViewerModel(),
            controls: ViewerControls(),
            presentSettings: { presentationCount += 1 }
        )
        let mainMenu = controller.makeMainMenu()
        let applicationMenu = try #require(mainMenu.item(withTitle: "OneView")?.submenu)
        let settings = try #require(applicationMenu.item(withTitle: OneViewL10n.string("menu.application.settings")))

        #expect(settings.keyEquivalent == ",")
        #expect(settings.keyEquivalentModifierMask == .command)
        #expect(settings.target === controller)

        controller.perform(settings.action, with: nil)
        controller.perform(settings.action, with: nil)
        #expect(presentationCount == 2)
    }

    @Test func helpUsesTheStandardShortcutAndOnePresentationOwner() throws {
        var presentationCount = 0
        let controller = OneViewMenuController(
            viewer: ViewerModel(),
            controls: ViewerControls(),
            presentHelp: { presentationCount += 1 }
        )
        let mainMenu = controller.makeMainMenu()
        let helpMenu = try #require(
            mainMenu.item(withTitle: OneViewL10n.string("menu.help"))?.submenu
        )
        let help = try #require(
            helpMenu.item(withTitle: OneViewL10n.string("menu.help.oneview_help"))
        )

        #expect(help.keyEquivalent == "?")
        #expect(help.keyEquivalentModifierMask == .command)
        #expect(help.target === controller)

        controller.perform(help.action, with: nil)
        controller.perform(help.action, with: nil)
        #expect(presentationCount == 2)
    }

    @Test func updateCommandUsesTheSingleInjectedUpdaterOwner() throws {
        let updates = UpdateCheckerSpy()
        let controller = OneViewMenuController(
            viewer: ViewerModel(),
            controls: ViewerControls(),
            updates: updates
        )
        let applicationMenu = try #require(
            controller.makeMainMenu().item(withTitle: "OneView")?.submenu
        )
        let update = try #require(applicationMenu.item(withTitle: OneViewL10n.string("menu.application.check_updates")))

        #expect(controller.validateMenuItem(update))
        controller.perform(update.action, with: nil)
        #expect(updates.checkCount == 1)

        updates.canCheckForUpdates = false
        #expect(!controller.validateMenuItem(update))
    }

    @Test func editMenuRoutesDocumentHistoryAndKeepsCanonicalClipboardActions() throws {
        let controller = OneViewMenuController(viewer: ViewerModel(), controls: ViewerControls())
        let editMenu = try #require(
            controller.makeMainMenu()
                .item(withTitle: OneViewL10n.string("menu.edit"))?.submenu
        )

        try expectItem(
            editMenu,
            title: OneViewL10n.string("menu.edit.undo"),
            action: NSSelectorFromString("undoTextEdit:"),
            key: "z"
        )
        try expectItem(
            editMenu,
            title: OneViewL10n.string("menu.edit.redo"),
            action: NSSelectorFromString("redoTextEdit:"),
            key: "z",
            modifiers: [.command, .shift]
        )
        #expect(editMenu.item(withTitle: OneViewL10n.string("menu.edit.undo"))?.target === controller)
        #expect(editMenu.item(withTitle: OneViewL10n.string("menu.edit.redo"))?.target === controller)
        try expectItem(
            editMenu,
            title: OneViewL10n.string("menu.edit.cut"),
            action: #selector(NSText.cut(_:)),
            key: "x"
        )
        try expectItem(
            editMenu,
            title: OneViewL10n.string("menu.edit.copy"),
            action: #selector(NSText.copy(_:)),
            key: "c"
        )
        try expectItem(
            editMenu,
            title: OneViewL10n.string("menu.edit.paste"),
            action: #selector(NSText.paste(_:)),
            key: "v"
        )
        let selectAll = try #require(editMenu.item(withTitle: OneViewL10n.string("menu.edit.select_all")))
        #expect(selectAll.keyEquivalent == "a")
        #expect(selectAll.keyEquivalentModifierMask == .command)
        #expect(selectAll.target is OneViewMenuController)
        let controlSelectAll = try #require(
            editMenu.items.first {
                $0.title == OneViewL10n.string("menu.edit.select_all") && $0.keyEquivalentModifierMask == .control
            }
        )
        #expect(controlSelectAll.isAlternate)
        #expect(controlSelectAll.target is OneViewMenuController)
    }

    @Test func clipboardCommandsAreOwnedByResponderChain() throws {
        let controller = OneViewMenuController(viewer: ViewerModel(), controls: ViewerControls())
        let editMenu = try #require(
            controller.makeMainMenu()
                .item(withTitle: OneViewL10n.string("menu.edit"))?.submenu
        )
        let commandTitles = [
            OneViewL10n.string("menu.edit.cut"),
            OneViewL10n.string("menu.edit.copy"),
            OneViewL10n.string("menu.edit.paste"),
        ]

        for title in commandTitles {
            let item = try #require(editMenu.item(withTitle: title))
            #expect(item.target == nil)
        }
    }

    @Test func unmodifiedArrowShortcutsNeverStealTextEditingNavigation() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-menu-text-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let firstURL = directory.appendingPathComponent("01.md")
        let secondURL = directory.appendingPathComponent("02.md")
        try Data("# First".utf8).write(to: firstURL)
        try Data("# Second".utf8).write(to: secondURL)

        let viewer = ViewerModel()
        let controller = OneViewMenuController(viewer: viewer, controls: ViewerControls())
        viewer.open(firstURL)
        try await waitUntil { viewer.canShowNext && viewer.isShowingTextDocument }
        let viewMenu = try #require(controller.makeMainMenu().item(withTitle: OneViewL10n.string("menu.view"))?.submenu)
        let next = try #require(viewMenu.item(withTitle: OneViewL10n.string("menu.view.next_file")))

        #expect(viewer.canShowNext)
        #expect(!controller.validateMenuItem(next))
    }

    @Test func recentMenuIsDisabledWhenEmptyAndBuiltOnlyWhenItsSubmenuOpens() throws {
        let suite = "oneview-menu-recent-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = RecentDocumentsStore(defaults: defaults)
        let controller = OneViewMenuController(
            viewer: ViewerModel(),
            controls: ViewerControls(),
            recentDocuments: store
        )
        let mainMenu = controller.makeMainMenu()
        let fileMenu = try #require(mainMenu.item(withTitle: OneViewL10n.string("menu.file"))?.submenu)
        let recentItem = try #require(fileMenu.item(withTitle: OneViewL10n.string("menu.file.open_recent")))
        let recentMenu = try #require(recentItem.submenu)

        #expect(!controller.validateMenuItem(recentItem))
        store.note(URL(fileURLWithPath: "/unmounted/recent.pdf"))
        controller.menuNeedsUpdate(fileMenu)
        #expect(recentMenu.items.isEmpty)

        controller.menuNeedsUpdate(recentMenu)
        #expect(recentMenu.items.map(\.title) == ["recent.pdf"])
        #expect(controller.validateMenuItem(recentItem))
    }

    private func makeMainMenu() -> NSMenu {
        OneViewMenuController(viewer: ViewerModel(), controls: ViewerControls()).makeMainMenu()
    }

    private func expectItem(
        _ menu: NSMenu,
        title: String,
        action: Selector,
        key: String,
        modifiers: NSEvent.ModifierFlags = .command
    ) throws {
        let item = try #require(menu.item(withTitle: title))
        #expect(item.action == action)
        #expect(item.keyEquivalent == key)
        #expect(item.keyEquivalentModifierMask == modifiers)
    }

    private func waitUntil(
        timeout: Duration = .seconds(1),
        _ condition: @escaping @MainActor () -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while !condition(), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(condition())
    }
}

@MainActor
private final class UpdateCheckerSpy: OneViewUpdateChecking {
    var canCheckForUpdates = true
    private(set) var checkCount = 0

    func checkForUpdates() {
        checkCount += 1
    }
}

private extension ViewerModel {
    var isShowingTextDocument: Bool {
        if case .presented(_, .text) = state { return true }
        return false
    }
}
