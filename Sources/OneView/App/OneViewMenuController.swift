import AppKit

@MainActor
final class OneViewMenuController: NSObject, NSMenuItemValidation {
    private let viewer: ViewerModel
    private let controls: ViewerControls
    private let recentDocuments: RecentDocumentsStore
    private let presentSettings: @MainActor () -> Void
    private var recentMenuItem: NSMenuItem?

    init(
        viewer: ViewerModel,
        controls: ViewerControls,
        recentDocuments: RecentDocumentsStore = .shared,
        presentSettings: @escaping @MainActor () -> Void = {}
    ) {
        self.viewer = viewer
        self.controls = controls
        self.recentDocuments = recentDocuments
        self.presentSettings = presentSettings
    }

    func makeMainMenu() -> NSMenu {
        let main = NSMenu()
        main.addItem(menuItem(title: "OneView", submenu: applicationMenu()))
        main.addItem(menuItem(title: "Файл", submenu: fileMenu()))
        main.addItem(menuItem(title: "Правка", submenu: editMenu()))
        main.addItem(menuItem(title: "Просмотр", submenu: viewMenu()))
        main.addItem(menuItem(title: "Окно", submenu: windowMenu()))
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
        case #selector(revealInFinder), #selector(renameFile), #selector(moveFileToTrash):
            viewer.selectedAsset != nil
        default: true
        }
    }

    private func applicationMenu() -> NSMenu {
        let menu = NSMenu(title: "OneView")
        menu.addItem(item("Об OneView", action: #selector(showAbout)))
        menu.addItem(.separator())
        menu.addItem(item("Настройки…", action: #selector(showSettings), key: ","))
        menu.addItem(.separator())
        menu.addItem(item("Скрыть OneView", action: #selector(NSApplication.hide(_:)), key: "h"))
        let hideOthers = item(
            "Скрыть остальные",
            action: #selector(NSApplication.hideOtherApplications(_:)),
            key: "h"
        )
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        menu.addItem(hideOthers)
        menu.addItem(item("Показать все", action: #selector(NSApplication.unhideAllApplications(_:))))
        menu.addItem(.separator())
        menu.addItem(item("Завершить OneView", action: #selector(NSApplication.terminate(_:)), key: "q"))
        return menu
    }

    private func fileMenu() -> NSMenu {
        let menu = NSMenu(title: "Файл")
        menu.addItem(item("Открыть…", action: #selector(open), key: "o"))
        let recentMenu = NSMenu(title: "Открыть недавние")
        recentMenu.autoenablesItems = false
        recentMenu.delegate = self
        let recentItem = menuItem(title: "Открыть недавние", submenu: recentMenu)
        recentItem.target = self
        recentMenuItem = recentItem
        menu.addItem(recentItem)
        menu.addItem(item("Сохранить", action: #selector(save), key: "s"))
        menu.addItem(.separator())
        menu.addItem(item("Показать в Finder", action: #selector(revealInFinder)))
        menu.addItem(item("Переименовать…", action: #selector(renameFile)))
        let trash = item(
            "Переместить в Корзину",
            action: #selector(moveFileToTrash),
            key: "\u{08}"
        )
        menu.addItem(trash)
        menu.addItem(.separator())
        menu.addItem(item("Закрыть окно", action: #selector(closeWindow), key: "w"))
        return menu
    }

    private func editMenu() -> NSMenu {
        let menu = NSMenu(title: "Правка")
        menu.addItem(item("Отменить", action: #selector(undoTextEdit), key: "z"))
        menu.addItem(item(
            "Повторить",
            action: #selector(redoTextEdit),
            key: "z",
            modifiers: [.command, .shift]
        ))
        menu.addItem(.separator())
        menu.addItem(responderItem("Вырезать", action: #selector(NSText.cut(_:)), key: "x"))
        menu.addItem(responderItem("Копировать", action: #selector(NSText.copy(_:)), key: "c"))
        menu.addItem(responderItem("Вставить", action: #selector(NSText.paste(_:)), key: "v"))
        menu.addItem(item("Выбрать все", action: #selector(selectAll), key: "a"))
        let controlSelectAll = item(
            "Выбрать все",
            action: #selector(selectAll),
            key: "a",
            modifiers: .control
        )
        controlSelectAll.isAlternate = true
        menu.addItem(controlSelectAll)
        menu.addItem(.separator())
        let find = responderItem(
            "Найти…",
            action: #selector(NSResponder.performTextFinderAction(_:)),
            key: "f"
        )
        find.tag = NSTextFinder.Action.showFindInterface.rawValue
        menu.addItem(find)
        return menu
    }

    private func viewMenu() -> NSMenu {
        let menu = NSMenu(title: "Просмотр")
        menu.addItem(item(
            "Предыдущий файл",
            action: #selector(previous),
            key: arrowKey(NSLeftArrowFunctionKey),
            modifiers: []
        ))
        menu.addItem(item(
            "Следующий файл",
            action: #selector(next),
            key: arrowKey(NSRightArrowFunctionKey),
            modifiers: []
        ))
        menu.addItem(item(
            "Предыдущая страница или кадр",
            action: #selector(previousFrame),
            key: arrowKey(NSUpArrowFunctionKey),
            modifiers: [.option]
        ))
        menu.addItem(item(
            "Следующая страница или кадр",
            action: #selector(nextFrame),
            key: arrowKey(NSDownArrowFunctionKey),
            modifiers: [.option]
        ))
        menu.addItem(item(
            "Воспроизвести или приостановить",
            action: #selector(togglePlayback),
            key: " ",
            modifiers: []
        ))
        let optionSpacePlayback = item(
            "Воспроизвести или приостановить",
            action: #selector(togglePlayback),
            key: " ",
            modifiers: [.option]
        )
        optionSpacePlayback.isAlternate = true
        menu.addItem(optionSpacePlayback)
        menu.addItem(.separator())
        addZoomItems(to: menu)
        menu.addItem(.separator())
        menu.addItem(item("Показать или скрыть интерфейс", action: #selector(toggleChrome), key: "i"))
        menu.addItem(item(
            "На весь экран",
            action: #selector(toggleFullScreen),
            key: "f",
            modifiers: [.command, .control]
        ))
        return menu
    }

    private func addZoomItems(to menu: NSMenu) {
        menu.addItem(item("Вместить", action: #selector(fit), key: "0"))
        menu.addItem(item("Исходный размер", action: #selector(actualSize), key: "1"))
        menu.addItem(item("Увеличить", action: #selector(zoomIn), key: "="))
        let shiftedZoomIn = item(
            "Увеличить",
            action: #selector(zoomIn),
            key: "+",
            modifiers: [.command, .shift]
        )
        shiftedZoomIn.isAlternate = true
        menu.addItem(shiftedZoomIn)
        menu.addItem(item("Уменьшить", action: #selector(zoomOut), key: "-"))
    }

    private func windowMenu() -> NSMenu {
        let menu = NSMenu(title: "Окно")
        menu.addItem(item("Свернуть", action: #selector(minimize), key: "m"))
        menu.addItem(item("Увеличить окно", action: #selector(zoomWindow)))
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

    @objc private func open() {
        viewer.presentOpenPanel()
    }

    @objc private func save() {
        viewer.saveTextDocument()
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
