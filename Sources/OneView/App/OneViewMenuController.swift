import AppKit

@MainActor
final class OneViewMenuController: NSObject, NSMenuItemValidation {
    private let viewer: ViewerModel
    private let controls: ViewerControls
    private let recentDocuments: RecentDocumentsStore
    private let updates: any OneViewUpdateChecking
    private let presentSettings: @MainActor () -> Void
    private let presentHelp: @MainActor () -> Void
    private let copyPasteboard: @MainActor () -> NSPasteboard
    private let applicationKeyWindow: @MainActor () -> NSWindow?
    private let sendApplicationAction: @MainActor (Selector, Any?, Any?) -> Bool
    private var recentMenuItem: NSMenuItem?

    init(
        viewer: ViewerModel,
        controls: ViewerControls,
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
        self.viewer = viewer
        self.controls = controls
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
        return switch menuItem.action {
        case #selector(previous): viewer.canShowPrevious && viewer.allowsMediaArrowShortcuts
        case #selector(next): viewer.canShowNext && viewer.allowsMediaArrowShortcuts
        case #selector(previousFrame): viewer.canShowPreviousFrame
        case #selector(nextFrame): viewer.canShowNextFrame
        case #selector(togglePlayback): viewer.canTogglePlayback
        case #selector(save): viewer.canSaveTextDocument
        case #selector(checkForUpdates): updates.canCheckForUpdates
        case #selector(revealInFinder), #selector(renameFile), #selector(moveFileToTrash):
            viewer.selectedAsset != nil
        default: true
        }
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
        let find = responderItem(
            OneViewL10n.string("menu.edit.find"),
            action: #selector(NSResponder.performTextFinderAction(_:)),
            key: "f"
        )
        find.tag = NSTextFinder.Action.showFindInterface.rawValue
        menu.addItem(find)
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
            modifiers: [.option]
        ))
        menu.addItem(item(
            OneViewL10n.string("menu.view.next_page_frame"),
            action: #selector(nextFrame),
            key: arrowKey(NSDownArrowFunctionKey),
            modifiers: [.option]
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
        addZoomItems(to: menu)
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
    }

    private func windowMenu() -> NSMenu {
        let menu = NSMenu(title: OneViewL10n.string("menu.window"))
        menu.addItem(item(OneViewL10n.string("menu.window.minimize"), action: #selector(minimize), key: "m"))
        menu.addItem(item(OneViewL10n.string("menu.window.zoom"), action: #selector(zoomWindow)))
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

    private func menuItem(title: String, submenu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = submenu
        return item
    }

    private func item(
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

    private func responderItem(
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

    private func actionBelongsToApplication(_ action: Selector) -> Bool {
        [
            #selector(NSApplication.hide(_:)),
            #selector(NSApplication.hideOtherApplications(_:)),
            #selector(NSApplication.unhideAllApplications(_:)),
            #selector(NSApplication.terminate(_:)),
        ].contains(action)
    }

    private func arrowKey(_ functionKey: Int) -> String {
        UnicodeScalar(functionKey).map(String.init) ?? ""
    }
}

private extension OneViewMenuController {
    @objc private func showAbout() {
        NSApp.orderFrontStandardAboutPanel(nil)
    }

    @objc private func showSettings() {
        presentSettings()
    }

    @objc private func showHelp() {
        presentHelp()
    }

    @objc private func checkForUpdates() {
        updates.checkForUpdates()
    }

    @objc private func open() {
        viewer.presentOpenPanel()
    }

    @objc private func save() {
        viewer.saveTextDocument()
    }

    @objc private func copyContent(_ sender: Any?) {
        if let presentation = focusedSVGPresentation(in: applicationKeyWindow()) {
            presentation.copyContent(to: copyPasteboard())
            return
        }
        _ = sendApplicationAction(
            #selector(NSText.copy(_:)),
            nil,
            sender
        )
    }

    private func focusedSVGPresentation(in keyWindow: NSWindow?) -> SVGPresentationController? {
        guard case let .svg(presentation)? = viewer.committedPresentation,
              let keyWindow,
              presentation.canvasView.window === keyWindow,
              Self.responder(keyWindow.firstResponder, belongsTo: presentation.canvasView)
        else { return nil }
        return presentation
    }

    @objc private func selectAll(_ sender: Any?) {
        let responder = NSApp.keyWindow?.firstResponder
        guard let webView = Self.textDocumentWebView(containing: responder) else {
            NSApp.sendAction(#selector(NSText.selectAll(_:)), to: responder, from: sender)
            return
        }
        webView.selectAllDocumentSource { handled in
            if !handled {
                NSApp.sendAction(#selector(NSText.selectAll(_:)), to: responder, from: sender)
            }
        }
    }

    @objc private func undoTextEdit(_ sender: Any?) {
        performTextDocumentCommand(
            sender: sender,
            fallback: Selector(("undo:")),
            command: { webView, completion in
                webView.undoDocumentEdit(completion: completion)
            }
        )
    }

    @objc private func redoTextEdit(_ sender: Any?) {
        performTextDocumentCommand(
            sender: sender,
            fallback: Selector(("redo:")),
            command: { webView, completion in
                webView.redoDocumentEdit(completion: completion)
            }
        )
    }

    @objc private func closeWindow() {
        NSApp.keyWindow?.performClose(nil)
    }

    @objc private func revealInFinder() {
        guard let asset = viewer.selectedAsset else { return }
        MediaFileActionController.shared.reveal(asset)
    }

    @objc private func renameFile() {
        guard let asset = viewer.selectedAsset else { return }
        MediaFileActionController.shared.requestRename(asset, viewer: viewer)
    }

    @objc private func moveFileToTrash() {
        guard let asset = viewer.selectedAsset else { return }
        MediaFileActionController.shared.moveToTrash(asset, viewer: viewer)
    }

    @objc private func openRecentDocument(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        viewer.open(url)
    }

    @objc private func previous() {
        viewer.showPrevious()
    }

    @objc private func next() {
        viewer.showNext()
    }

    @objc private func previousFrame() {
        viewer.showPreviousFrame()
    }

    @objc private func nextFrame() {
        viewer.showNextFrame()
    }

    @objc private func togglePlayback() {
        viewer.togglePlayback()
    }

    @objc private func fit() {
        controls.perform(.fit)
    }

    @objc private func actualSize() {
        controls.perform(.actualSize)
    }

    @objc private func zoomIn() {
        controls.perform(.zoomIn)
    }

    @objc private func zoomOut() {
        controls.perform(.zoomOut)
    }

    @objc private func toggleChrome() {
        viewer.toggleChrome()
    }

    @objc private func toggleFullScreen() {
        NSApp.keyWindow?.toggleFullScreen(nil)
    }

    @objc private func minimize() {
        NSApp.keyWindow?.performMiniaturize(nil)
    }

    @objc private func zoomWindow() {
        NSApp.keyWindow?.performZoom(nil)
    }

    private func performTextDocumentCommand(
        sender: Any?,
        fallback: Selector,
        command: (TextDocumentWebView, @escaping @MainActor (Bool) -> Void) -> Void
    ) {
        let responder = NSApp.keyWindow?.firstResponder
        guard let webView = Self.textDocumentWebView(containing: responder) else {
            NSApp.sendAction(fallback, to: responder, from: sender)
            return
        }
        command(webView) { handled in
            if !handled {
                NSApp.sendAction(fallback, to: responder, from: sender)
            }
        }
    }

    private static func textDocumentWebView(containing responder: NSResponder?) -> TextDocumentWebView? {
        guard let view = responder as? NSView else { return nil }
        return sequence(first: view, next: \.superview)
            .compactMap { $0 as? TextDocumentWebView }
            .first
    }

    private static func responder(_ responder: NSResponder?, belongsTo ancestor: NSView) -> Bool {
        guard let view = responder as? NSView else { return false }
        return view === ancestor || view.isDescendant(of: ancestor)
    }
}

extension OneViewMenuController: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let recentMenu = recentMenuItem?.submenu, menu === recentMenu else { return }
        menu.removeAllItems()
        let urls = recentDocuments.urls
        for url in urls {
            let entry = NSMenuItem(
                title: url.lastPathComponent,
                action: #selector(openRecentDocument(_:)),
                keyEquivalent: ""
            )
            entry.target = self
            entry.representedObject = url
            menu.addItem(entry)
        }
        recentMenuItem?.isEnabled = !urls.isEmpty
    }
}
