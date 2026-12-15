import AppKit
@testable import OneView
@testable import OneViewApplication
import Testing
import UniformTypeIdentifiers

@MainActor
@Suite(.serialized)
struct OneViewMenuControllerTests {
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
            action: NSSelectorFromString("copyContent:"),
            key: "c"
        )
        #expect(editMenu.item(withTitle: OneViewL10n.string("menu.edit.copy"))?.target === controller)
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

    @Test func genericClipboardCommandsUseResponderChainAndCopyUsesTheFormatOwner() throws {
        let controller = OneViewMenuController(viewer: ViewerModel(), controls: ViewerControls())
        let editMenu = try #require(
            controller.makeMainMenu()
                .item(withTitle: OneViewL10n.string("menu.edit"))?.submenu
        )
        let responderCommandTitles = [
            OneViewL10n.string("menu.edit.cut"),
            OneViewL10n.string("menu.edit.paste"),
        ]

        for title in responderCommandTitles {
            let item = try #require(editMenu.item(withTitle: title))
            #expect(item.target == nil)
        }
        let copy = try #require(editMenu.item(withTitle: OneViewL10n.string("menu.edit.copy")))
        #expect(copy.target === controller)
        #expect(copy.action == NSSelectorFromString("copyContent:"))
    }

    @Test func copyCommandUsesTheCommittedSVGExactSourceAndCurrentFileURL() throws {
        let fixture = try StaticStyledSVGFixture()
        defer { fixture.cleanUp() }
        let source = try SVGPreparedSourceLoader.loadSynchronously(fixture.url)
        let presentation = SVGPresentationController(source: source, autoplay: false)
        defer { presentation.invalidate() }
        let viewerWindow = NSWindow(
            contentRect: CGRect(x: 100, y: 100, width: 320, height: 180),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        viewerWindow.contentView = presentation.canvasView
        NativeTestApplication.order(viewerWindow, asKey: true)
        #expect(viewerWindow.makeFirstResponder(presentation.canvasView.inputSurface))
        defer { viewerWindow.orderOut(nil) }
        let viewer = ViewerModel()
        let asset = ImageAsset(url: fixture.url)
        viewer.publishState(.presented(asset, .svg(presentation)))
        let pasteboard = NSPasteboard(name: .init("oneview-menu-svg-copy-\(UUID().uuidString)"))
        var requestedPasteboardCount = 0
        let controller = OneViewMenuController(
            viewer: viewer,
            controls: ViewerControls(),
            copyPasteboard: {
                requestedPasteboardCount += 1
                return pasteboard
            },
            applicationKeyWindow: { viewerWindow }
        )
        let editMenu = try #require(
            controller.makeMainMenu()
                .item(withTitle: OneViewL10n.string("menu.edit"))?.submenu
        )
        let copy = try #require(editMenu.item(withTitle: OneViewL10n.string("menu.edit.copy")))

        controller.perform(copy.action, with: copy)

        #expect(requestedPasteboardCount == 1)
        #expect(
            pasteboard.data(forType: .init(UTType.svg.identifier)) == source.sourceData
        )
        #expect(pasteboard.string(forType: .fileURL) == fixture.url.absoluteString)
    }

    @Test func copyInAnotherKeyWindowKeepsTheNativeResponderChainAsOwner() throws {
        let fixture = try StaticStyledSVGFixture()
        defer { fixture.cleanUp() }
        let presentation = try SVGPresentationController(
            source: SVGPreparedSourceLoader.loadSynchronously(fixture.url),
            autoplay: false
        )
        defer { presentation.invalidate() }
        let viewerWindow = NSWindow(
            contentRect: CGRect(x: 100, y: 100, width: 320, height: 180),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        viewerWindow.contentView = presentation.canvasView
        NativeTestApplication.order(viewerWindow)
        defer { viewerWindow.orderOut(nil) }
        let viewer = ViewerModel()
        viewer.publishState(.presented(ImageAsset(url: fixture.url), .svg(presentation)))
        var requestedSVGPasteboardCount = 0
        let textResponder = CopyResponder(frame: CGRect(x: 0, y: 0, width: 100, height: 30))
        let textWindow = NSWindow(
            contentRect: CGRect(x: 450, y: 100, width: 200, height: 100),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        textWindow.contentView = textResponder
        NativeTestApplication.order(textWindow, asKey: true)
        #expect(textWindow.makeFirstResponder(textResponder))
        defer { textWindow.orderOut(nil) }
        let controller = OneViewMenuController(
            viewer: viewer,
            controls: ViewerControls(),
            copyPasteboard: {
                requestedSVGPasteboardCount += 1
                return .general
            },
            applicationKeyWindow: { textWindow },
            sendApplicationAction: { selector, target, sender in
                #expect(selector == #selector(NSText.copy(_:)))
                #expect(target == nil)
                return textResponder.tryToPerform(selector, with: sender)
            }
        )
        let copy = try #require(
            controller.makeMainMenu()
                .item(withTitle: OneViewL10n.string("menu.edit"))?.submenu?
                .item(withTitle: OneViewL10n.string("menu.edit.copy"))
        )

        controller.perform(copy.action, with: copy)

        #expect(requestedSVGPasteboardCount == 0)
        #expect(textResponder.copyCount == 1)
    }

    @Test func unmodifiedArrowsNavigateTextFilesUntilAnInputActuallyOwnsFocus() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-menu-text-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let firstURL = directory.appendingPathComponent("01.md")
        let secondURL = directory.appendingPathComponent("02.md")
        try Data("# First".utf8).write(to: firstURL)
        try Data("# Second".utf8).write(to: secondURL)

        let viewer = ViewerModel()
        let inputWindow = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 600, height: 400),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        defer { inputWindow.orderOut(nil) }
        let controller = OneViewMenuController(
            viewer: viewer,
            controls: ViewerControls(),
            applicationKeyWindow: { inputWindow }
        )

        viewer.open(firstURL)
        try await waitUntil { viewer.canShowNext && viewer.isShowingTextDocument }
        let viewMenu = try #require(controller.makeMainMenu().item(withTitle: OneViewL10n.string("menu.view"))?.submenu)
        let next = try #require(viewMenu.item(withTitle: OneViewL10n.string("menu.view.next_file")))

        #expect(viewer.canShowNext)
        #expect(controller.validateMenuItem(next))
        let field = NSTextField(frame: CGRect(x: 10, y: 10, width: 200, height: 30))
        inputWindow.contentView?.addSubview(field)
        inputWindow.makeFirstResponder(field)
        #expect(!controller.validateMenuItem(next))
        inputWindow.makeFirstResponder(nil)
        #expect(controller.validateMenuItem(next))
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
        timeout: Duration = .seconds(5),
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

@MainActor
private final class CopyResponder: NSView {
    private(set) var copyCount = 0

    override var acceptsFirstResponder: Bool {
        true
    }

    @objc func copy(_: Any?) {
        copyCount += 1
    }
}

private extension ViewerModel {
    var isShowingTextDocument: Bool {
        if case .presented(_, .text) = state { return true }
        return false
    }
}

extension OneViewMenuControllerTests {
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
}

extension OneViewMenuControllerTests {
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

    @Test func viewMenuExposesRotateLeftAndRightWithPreviewShortcuts() throws {
        let controls = ViewerControls()
        let controller = OneViewMenuController(
            viewer: ViewerModel(),
            controls: controls
        )
        let viewMenu = try #require(
            controller.makeMainMenu()
                .item(withTitle: OneViewL10n.string("menu.view"))?.submenu
        )
        let rotateLeft = try #require(
            viewMenu.item(withTitle: OneViewL10n.string("menu.view.rotate_left"))
        )
        let rotateRight = try #require(
            viewMenu.item(withTitle: OneViewL10n.string("menu.view.rotate_right"))
        )

        #expect(rotateLeft.keyEquivalent == "l")
        #expect(rotateLeft.keyEquivalentModifierMask == .command)
        #expect(rotateRight.keyEquivalent == "r")
        #expect(rotateRight.keyEquivalentModifierMask == .command)
        #expect(!controller.validateMenuItem(rotateLeft))
        #expect(!controller.validateMenuItem(rotateRight))

        controller.perform(rotateLeft.action, with: rotateLeft)
        #expect(controls.command?.command == .rotateLeft)
        controller.perform(rotateRight.action, with: rotateRight)
        #expect(controls.command?.command == .rotateRight)
    }
}
