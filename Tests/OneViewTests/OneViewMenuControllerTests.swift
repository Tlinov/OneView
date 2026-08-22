import AppKit
@testable import OneView
import Testing

@MainActor
struct OneViewMenuControllerTests {
    @Test func mainMenuContainsNativeEditMenu() throws {
        let menu = makeMainMenu()
        let editItem = try #require(menu.item(withTitle: "Правка"))
        let editMenu = try #require(editItem.submenu)

        #expect(editMenu.item(withTitle: "Отменить") != nil)
        #expect(editMenu.item(withTitle: "Повторить") != nil)
        #expect(editMenu.item(withTitle: "Вырезать") != nil)
        #expect(editMenu.item(withTitle: "Копировать") != nil)
        #expect(editMenu.item(withTitle: "Вставить") != nil)
        #expect(editMenu.item(withTitle: "Выбрать все") != nil)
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
        let settings = try #require(applicationMenu.item(withTitle: "Настройки…"))

        #expect(settings.keyEquivalent == ",")
        #expect(settings.keyEquivalentModifierMask == .command)
        #expect(settings.target === controller)

        controller.perform(settings.action, with: nil)
        controller.perform(settings.action, with: nil)
        #expect(presentationCount == 2)
    }

    @Test func editMenuRoutesDocumentHistoryAndKeepsCanonicalClipboardActions() throws {
        let controller = OneViewMenuController(viewer: ViewerModel(), controls: ViewerControls())
        let editMenu = try #require(controller.makeMainMenu().item(withTitle: "Правка")?.submenu)

        try expectItem(editMenu, title: "Отменить", action: NSSelectorFromString("undoTextEdit:"), key: "z")
        try expectItem(
            editMenu,
            title: "Повторить",
            action: NSSelectorFromString("redoTextEdit:"),
            key: "z",
            modifiers: [.command, .shift]
        )
        #expect(editMenu.item(withTitle: "Отменить")?.target === controller)
        #expect(editMenu.item(withTitle: "Повторить")?.target === controller)
        try expectItem(editMenu, title: "Вырезать", action: #selector(NSText.cut(_:)), key: "x")
        try expectItem(editMenu, title: "Копировать", action: #selector(NSText.copy(_:)), key: "c")
        try expectItem(editMenu, title: "Вставить", action: #selector(NSText.paste(_:)), key: "v")
        let selectAll = try #require(editMenu.item(withTitle: "Выбрать все"))
        #expect(selectAll.keyEquivalent == "a")
        #expect(selectAll.keyEquivalentModifierMask == .command)
        #expect(selectAll.target is OneViewMenuController)
        let controlSelectAll = try #require(
            editMenu.items.first {
                $0.title == "Выбрать все" && $0.keyEquivalentModifierMask == .control
            }
        )
        #expect(controlSelectAll.isAlternate)
        #expect(controlSelectAll.target is OneViewMenuController)
    }

    @Test func clipboardCommandsAreOwnedByResponderChain() throws {
        let controller = OneViewMenuController(viewer: ViewerModel(), controls: ViewerControls())
        let editMenu = try #require(controller.makeMainMenu().item(withTitle: "Правка")?.submenu)
        let commandTitles = ["Вырезать", "Копировать", "Вставить"]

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
        let viewMenu = try #require(controller.makeMainMenu().item(withTitle: "Просмотр")?.submenu)
        let next = try #require(viewMenu.item(withTitle: "Следующий файл"))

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
        let fileMenu = try #require(mainMenu.item(withTitle: "Файл")?.submenu)
        let recentItem = try #require(fileMenu.item(withTitle: "Открыть недавние"))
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

private extension ViewerModel {
    var isShowingTextDocument: Bool {
        if case .presented(_, .text) = state { return true }
        return false
    }
}
