import AppKit
import OneView

@MainActor
final class OneViewMenuController: NSObject, NSMenuItemValidation {
    private let resolveViewer: @MainActor () -> ViewerModel
    private let resolveControls: @MainActor () -> ViewerControls
    let recentDocuments: RecentDocumentsStore
    let updates: any OneViewUpdateChecking
    let presentSettings: @MainActor () -> Void
    let presentHelp: @MainActor () -> Void
    let copyPasteboard: @MainActor () -> NSPasteboard
    let applicationKeyWindow: @MainActor () -> NSWindow?
    let sendApplicationAction: @MainActor (Selector, Any?, Any?) -> Bool
    var recentMenuItem: NSMenuItem?
    var presentDrafts: (@MainActor () -> Void)?

    @objc func recoverDrafts() {
        presentDrafts?()
    }

    var viewer: ViewerModel {
        resolveViewer()
    }

    var controls: ViewerControls {
        resolveControls()
    }

    init(
        viewer: ViewerModel,
        controls: ViewerControls,
        activeViewer: (@MainActor () -> ViewerModel)? = nil,
        activeControls: (@MainActor () -> ViewerControls)? = nil,
        recentDocuments: RecentDocumentsStore = .shared,
        updates: (any OneViewUpdateChecking)? = nil,
        presentSettings: @escaping @MainActor () -> Void = {},
        presentHelp: @escaping @MainActor () -> Void = {},
        copyPasteboard: @escaping @MainActor () -> NSPasteboard = { .general },
        applicationKeyWindow: @escaping @MainActor () -> NSWindow? = { NSApp.keyWindow },
        sendApplicationAction: @escaping @MainActor (Selector, Any?, Any?) -> Bool = {
            NSApp.sendAction($0, to: $1, from: $2)
        }
    ) {
        resolveViewer = activeViewer ?? { viewer }
        resolveControls = activeControls ?? { controls }
        self.recentDocuments = recentDocuments
        self.updates = updates ?? UnavailableUpdateChecker.shared
        self.presentSettings = presentSettings
        self.presentHelp = presentHelp
        self.copyPasteboard = copyPasteboard
        self.applicationKeyWindow = applicationKeyWindow
        self.sendApplicationAction = sendApplicationAction
    }

    func makeMainMenu() -> NSMenu {
        let main = NSMenu()
        main.addItem(menuItem(title: "OneView", submenu: applicationMenu()))
        main.addItem(menuItem(title: OneViewL10n.string("menu.file"), submenu: fileMenu()))
        main.addItem(menuItem(title: OneViewL10n.string("menu.edit"), submenu: editMenu()))
        main.addItem(menuItem(title: OneViewL10n.string("menu.view"), submenu: viewMenu()))
        main.addItem(menuItem(title: OneViewL10n.string("menu.window"), submenu: windowMenu()))
        main.addItem(menuItem(title: OneViewL10n.string("menu.help"), submenu: helpMenu()))
        return main
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem === recentMenuItem {
            return !recentDocuments.urls.isEmpty
        }
        if let validation = validateReadingCommand(menuItem) ?? validateDocumentCommand(menuItem.action) {
            return validation
        }
        return switch menuItem.action {
        case #selector(previous): viewer.canShowPrevious && !activeInputOwnsKeys
        case #selector(next): viewer.canShowNext && !activeInputOwnsKeys
        case #selector(previousFrame): viewer.canShowPreviousFrame && !activeInputOwnsKeys
        case #selector(nextFrame): viewer.canShowNextFrame && !activeInputOwnsKeys
        case #selector(togglePlayback): viewer.canTogglePlayback
        case #selector(save): viewer.canSaveTextDocument
        case #selector(checkForUpdates): updates.canCheckForUpdates
        default: true
        }
    }

    var activeInputOwnsKeys: Bool {
        ViewerInputFocus.ownsKeys(applicationKeyWindow()?.firstResponder)
    }

    private func applicationMenu() -> NSMenu {
        let menu = NSMenu(title: "OneView")
        menu.addItem(item(OneViewL10n.string("menu.application.about"), action: #selector(showAbout)))
        menu.addItem(item(OneViewL10n.string("menu.application.check_updates"), action: #selector(checkForUpdates)))
        menu.addItem(.separator())
        menu.addItem(item(OneViewL10n.string("menu.application.settings"), action: #selector(showSettings), key: ","))
        menu.addItem(.separator())
        menu.addItem(item(
            OneViewL10n.string("menu.application.hide"),
            action: #selector(NSApplication.hide(_:)),
            key: "h"
        ))
        let hideOthers = item(
            OneViewL10n.string("menu.application.hide_others"),
            action: #selector(NSApplication.hideOtherApplications(_:)),
            key: "h"
        )
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        menu.addItem(hideOthers)
        menu.addItem(item(
            OneViewL10n.string("menu.application.show_all"),
            action: #selector(NSApplication.unhideAllApplications(_:))
        ))
        menu.addItem(.separator())
        menu.addItem(item(
            OneViewL10n.string("menu.application.quit"),
            action: #selector(NSApplication.terminate(_:)),
            key: "q"
        ))
        return menu
    }

    private func fileMenu() -> NSMenu {
        let menu = NSMenu(title: OneViewL10n.string("menu.file"))
        menu.addItem(item(OneViewL10n.string("menu.file.open"), action: #selector(open), key: "o"))
        let recentMenu = NSMenu(title: OneViewL10n.string("menu.file.open_recent"))
        recentMenu.autoenablesItems = false
        recentMenu.delegate = self
        let recentItem = menuItem(title: OneViewL10n.string("menu.file.open_recent"), submenu: recentMenu)
        recentItem.target = self
        recentMenuItem = recentItem
        menu.addItem(recentItem)
        menu.addItem(item(OneViewL10n.string("menu.file.save"), action: #selector(save), key: "s"))
        if presentDrafts != nil {
            menu.addItem(item(OneViewL10n.string("draft.recover"), action: #selector(recoverDrafts)))
        }
        menu.addItem(.separator())
        menu.addItem(item(OneViewL10n.string("menu.file.reveal"), action: #selector(revealInFinder)))
        menu.addItem(item(OneViewL10n.string("menu.file.rename"), action: #selector(renameFile)))
        let trash = item(
            OneViewL10n.string("menu.file.trash"),
            action: #selector(moveFileToTrash),
            key: "\u{08}"
        )
        menu.addItem(trash)
        menu.addItem(.separator())
        menu.addItem(item(OneViewL10n.string("pdf.print"), action: #selector(printPDF), key: "p"))
        menu.addItem(item(OneViewL10n.string("menu.file.close"), action: #selector(closeWindow), key: "w"))
        return menu
    }

    private func editMenu() -> NSMenu {
        let menu = NSMenu(title: OneViewL10n.string("menu.edit"))
        menu.addItem(item(OneViewL10n.string("menu.edit.undo"), action: #selector(undoTextEdit), key: "z"))
        menu.addItem(item(
            OneViewL10n.string("menu.edit.redo"),
            action: #selector(redoTextEdit),
            key: "z",
            modifiers: [.command, .shift]
        ))
        menu.addItem(.separator())
        menu.addItem(responderItem(OneViewL10n.string("menu.edit.cut"), action: #selector(NSText.cut(_:)), key: "x"))
        menu.addItem(item(OneViewL10n.string("menu.edit.copy"), action: #selector(copyContent), key: "c"))
        menu.addItem(responderItem(
            OneViewL10n.string("menu.edit.paste"),
            action: #selector(NSText.paste(_:)),
            key: "v"
        ))
        menu.addItem(item(OneViewL10n.string("menu.edit.select_all"), action: #selector(selectAll), key: "a"))
        let controlSelectAll = item(
            OneViewL10n.string("menu.edit.select_all"),
            action: #selector(selectAll),
            key: "a",
            modifiers: .control
        )
        controlSelectAll.isAlternate = true
        menu.addItem(controlSelectAll)
        menu.addItem(.separator())
        let find = item(
            OneViewL10n.string("menu.edit.find"),
            action: #selector(findInDocument),
            key: "f"
        )
        find.tag = NSTextFinder.Action.showFindInterface.rawValue
        menu.addItem(find)
        menu.addItem(item(OneViewL10n.string("pdf.next_match"), action: #selector(findNext), key: "g"))
        menu.addItem(item(
            OneViewL10n.string("pdf.previous_match"),
            action: #selector(findPrevious),
            key: "g",
            modifiers: [.command, .shift]
        ))
        menu.addItem(item(OneViewL10n.string("text.copy_displayed"), action: #selector(copyDisplayedText)))
        return menu
    }

    private func viewMenu() -> NSMenu {
        let menu = NSMenu(title: OneViewL10n.string("menu.view"))
        menu.addItem(item(
            OneViewL10n.string("menu.view.previous_file"),
            action: #selector(previous),
            key: arrowKey(NSLeftArrowFunctionKey),
            modifiers: []
        ))
        menu.addItem(item(
            OneViewL10n.string("menu.view.next_file"),
            action: #selector(next),
            key: arrowKey(NSRightArrowFunctionKey),
            modifiers: []
        ))
        menu.addItem(item(
            OneViewL10n.string("menu.view.previous_page_frame"),
            action: #selector(previousFrame),
            key: arrowKey(NSUpArrowFunctionKey),
            modifiers: []
        ))
        menu.addItem(item(
            OneViewL10n.string("menu.view.next_page_frame"),
            action: #selector(nextFrame),
            key: arrowKey(NSDownArrowFunctionKey),
            modifiers: []
        ))
        menu.addItem(item(
            OneViewL10n.string("menu.view.play_pause"),
            action: #selector(togglePlayback),
            key: " ",
            modifiers: []
        ))
        let optionSpacePlayback = item(
            OneViewL10n.string("menu.view.play_pause"),
            action: #selector(togglePlayback),
            key: " ",
            modifiers: [.option]
        )
        optionSpacePlayback.isAlternate = true
        menu.addItem(optionSpacePlayback)
        menu.addItem(.separator())
        menu.addItem(item(OneViewL10n.string("text.view_source"), action: #selector(toggleTextSource)))
        addZoomItems(to: menu)
        menu.addItem(item(OneViewL10n.string("pdf.fit_width"), action: #selector(fitWidth), key: "2"))
        menu.addItem(item(OneViewL10n.string("pdf.fit_text"), action: #selector(fitTextColumn), key: "3"))
        menu.addItem(item(
            OneViewL10n.string("pdf.go_to_page_or_section"),
            action: #selector(goToPDFPageOrSection),
            key: "j"
        ))
        menu.addItem(item(OneViewL10n.string("pdf.back"), action: #selector(pdfBack), key: "["))
        menu.addItem(item(OneViewL10n.string("pdf.forward"), action: #selector(pdfForward), key: "]"))
        menu.addItem(.separator())
        menu.addItem(item(OneViewL10n.string("menu.view.toggle_chrome"), action: #selector(toggleChrome), key: "i"))
        menu.addItem(item(
            OneViewL10n.string("menu.view.full_screen"),
            action: #selector(toggleFullScreen),
            key: "f",
            modifiers: [.command, .control]
        ))
        return menu
    }

    private func addZoomItems(to menu: NSMenu) {
        menu.addItem(item(OneViewL10n.string("menu.view.fit"), action: #selector(fit), key: "0"))
        menu.addItem(item(OneViewL10n.string("menu.view.actual_size"), action: #selector(actualSize), key: "1"))
        menu.addItem(item(OneViewL10n.string("menu.view.zoom_in"), action: #selector(zoomIn), key: "="))
        let shiftedZoomIn = item(
            OneViewL10n.string("menu.view.zoom_in"),
            action: #selector(zoomIn),
            key: "+",
            modifiers: [.command, .shift]
        )
        shiftedZoomIn.isAlternate = true
        menu.addItem(shiftedZoomIn)
        menu.addItem(item(OneViewL10n.string("menu.view.zoom_out"), action: #selector(zoomOut), key: "-"))
        menu.addItem(item(OneViewL10n.string("menu.view.rotate_left"), action: #selector(rotateLeft), key: "l"))
        menu.addItem(item(OneViewL10n.string("menu.view.rotate_right"), action: #selector(rotateRight), key: "r"))
    }

    private func windowMenu() -> NSMenu {
        let menu = NSMenu(title: OneViewL10n.string("menu.window"))
        menu.addItem(item(OneViewL10n.string("menu.window.minimize"), action: #selector(minimize), key: "m"))
        menu.addItem(item(OneViewL10n.string("menu.window.zoom"), action: #selector(zoomWindow)))
        NSApp?.windowsMenu = menu
        return menu
    }

    private func helpMenu() -> NSMenu {
        let menu = NSMenu(title: OneViewL10n.string("menu.help"))
        menu.addItem(item(
            OneViewL10n.string("menu.help.oneview_help"),
            action: #selector(showHelp),
            key: "?"
        ))
        return menu
    }
}

private extension OneViewMenuController {
    func menuItem(title: String, submenu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = submenu
        return item
    }

    func item(
        _ title: String,
        action: Selector,
        key: String = "",
        modifiers: NSEvent.ModifierFlags = .command
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = actionBelongsToApplication(action) ? NSApp : self
        item.keyEquivalentModifierMask = modifiers
        return item
    }

    func responderItem(
        _ title: String,
        action: Selector,
        key: String,
        modifiers: NSEvent.ModifierFlags = .command
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = nil
        item.keyEquivalentModifierMask = modifiers
        return item
    }

    func actionBelongsToApplication(_ action: Selector) -> Bool {
        [
            #selector(NSApplication.hide(_:)),
            #selector(NSApplication.hideOtherApplications(_:)),
            #selector(NSApplication.unhideAllApplications(_:)),
            #selector(NSApplication.terminate(_:)),
        ].contains(action)
    }

    func arrowKey(_ functionKey: Int) -> String {
        UnicodeScalar(functionKey).map(String.init) ?? ""
    }
}
