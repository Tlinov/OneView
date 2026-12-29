import AppKit
@preconcurrency import PDFKit

extension OneViewPDFView {
    @discardableResult
    func consumeSmoothWheel(_ event: NSEvent, atWindowPoint windowPoint: CGPoint) -> Bool {
        guard SmoothWheelScrollPhysics.shouldSmooth(event),
              pointerTargetsSelf(atWindowPoint: windowPoint)
        else { return false }
        scrollRouter.reset()
        smoothWheelScroll.enqueue(scrollingDeltaY: event.scrollingDeltaY)
        return true
    }

    func stopSmoothScroll() {
        smoothWheelScroll.stop()
    }

    func setCursorFor(_ area: PDFAreaOfInterest, atWindowPoint windowPoint: CGPoint) {
        guard let hitView = hitView(atWindowPoint: windowPoint) else {
            super.setCursorFor(area)
            return
        }
        if hitView === self || hitView.isDescendant(of: self) {
            super.setCursorFor(area)
            return
        }
        if !Self.isEditableTextInput(hitView) {
            NSCursor.arrow.set()
        }
    }

    func pointerTargetsSelf(atWindowPoint windowPoint: CGPoint) -> Bool {
        guard let hitView = hitView(atWindowPoint: windowPoint) else { return true }
        return hitView === self || hitView.isDescendant(of: self)
    }

    private func hitView(atWindowPoint windowPoint: CGPoint) -> NSView? {
        guard let root = window?.contentView else { return nil }
        let rootPoint = root.superview?.convert(windowPoint, from: nil) ?? windowPoint
        return root.hitTest(rootPoint)
    }

    private static func isEditableTextInput(_ view: NSView) -> Bool {
        (view as? NSTextView)?.isEditable == true || (view as? NSTextField)?.isEditable == true
    }

    func handleKey(_ event: NSEvent) -> Bool {
        if event.keyCode == 53, owner?.linkPreview.activePreview != nil {
            owner?.linkPreview.dismiss()
            return true
        }
        if event.modifierFlags.intersection([.command, .control, .option]) == .command {
            return handleCommandKey(event)
        }
        guard event.modifierFlags.isDisjoint(with: [.command, .control, .option]) else { return false }
        if handleArrowKey(event.keyCode, isRepeat: event.isARepeat) { return true }
        switch event.keyCode {
        case 116: owner?.scrollViewport(forward: false)
        case 121: owner?.scrollViewport(forward: true)
        default: return false
        }
        return true
    }

    /// Arrows read the document like the trackpad does: they scroll while the
    /// page has room in that direction. Only a fresh horizontal press at a real
    /// edge changes file, so a held key cannot overshoot into the next file.
    func handleArrowKey(
        _ keyCode: UInt16,
        isRepeat: Bool,
        navigateSibling: ((NavigationDirection) -> Void)? = nil
    ) -> Bool {
        let step = Self.keyboardLineStep
        switch keyCode {
        case 123:
            if owner?.scrollViewport(by: CGPoint(x: -step, y: 0)) != true, !isRepeat {
                navigateIfAvailable(.previous, override: navigateSibling)
            }
        case 124:
            if owner?.scrollViewport(by: CGPoint(x: step, y: 0)) != true, !isRepeat {
                navigateIfAvailable(.next, override: navigateSibling)
            }
        case 126:
            scrollOrStepPage(verticalDelta: -step, forward: false)
        case 125:
            scrollOrStepPage(verticalDelta: step, forward: true)
        default: return false
        }
        return true
    }

    static let keyboardLineStep: CGFloat = 40

    private func scrollOrStepPage(verticalDelta: CGFloat, forward: Bool) {
        if owner?.isAtWindowCoupledScale == false {
            owner?.scrollViewport(by: CGPoint(x: 0, y: verticalDelta))
        } else if forward {
            goToNextPage(nil)
        } else {
            goToPreviousPage(nil)
        }
    }

    private func navigateIfAvailable(
        _ direction: NavigationDirection,
        override: ((NavigationDirection) -> Void)? = nil
    ) {
        if let override {
            override(direction)
        } else if canNavigateHorizontally(direction) {
            navigateHorizontally(direction)
        }
    }

    private func handleCommandKey(_ event: NSEvent) -> Bool {
        guard let key = event.charactersIgnoringModifiers?.lowercased(),
              let owner
        else { return false }
        let actions: [String: (PDFPresentationController) -> Void] = [
            "0": { $0.fitPage() },
            "1": { $0.showActualSize() },
            "2": { $0.fitWidth() },
            "3": { $0.fitTextColumn() },
            "j": { $0.toggleNavigator() },
            "l": { $0.rotateLeft() },
            "r": { $0.rotateRight() },
            "f": { $0.openSearch() },
            "[": { $0.goBack() },
            "]": { $0.goForward() },
            "p": { $0.printDocument() },
        ]
        if let action = actions[key] {
            action(owner)
            return true
        }
        guard key == "g" else { return false }
        owner.nextSearchResult(forward: !event.modifierFlags.contains(.shift))
        return true
    }

    func handleMonitoredMouseMoved(_ event: NSEvent, at point: CGPoint) {
        guard let owner else { return }
        let optionOnly = event.modifierFlags.intersection([.command, .control, .option]) == .option
        if optionOnly, bounds.contains(point), pointerTargetsSelf(atWindowPoint: event.locationInWindow) {
            _ = owner.evaluateLinkPreview(at: point, pinned: false)
        } else if owner.linkPreview.activePreview?.isPinned == false, !owner.linkPreview.isPointerInsideCard {
            owner.linkPreview.scheduleUnpinnedDismiss()
        }
    }

    func handleMonitoredFlagsChanged(_ event: NSEvent) {
        guard let owner, let window else { return }
        let optionOnly = event.modifierFlags.intersection([.command, .control, .option]) == .option
        if optionOnly {
            let windowPoint = window.convertPoint(fromScreen: NSEvent.mouseLocation)
            let point = convert(windowPoint, from: nil)
            if bounds.contains(point), pointerTargetsSelf(atWindowPoint: windowPoint) {
                _ = owner.evaluateLinkPreview(at: point, pinned: false)
            }
        } else if owner.linkPreview.activePreview?.isPinned == false, !owner.linkPreview.isPointerInsideCard {
            owner.linkPreview.scheduleUnpinnedDismiss(delay: .milliseconds(80))
        }
    }

    func handleMonitoredPressure(_ event: NSEvent, at point: CGPoint) -> Bool {
        guard event.stage == 2,
              let owner,
              pointerTargetsSelf(atWindowPoint: event.locationInWindow)
        else { return false }
        return owner.evaluateLinkPreview(at: point, pinned: true)
    }

    func handleMonitoredLeftMouseDown(at point: CGPoint) {
        guard let owner, let document = owner.ownedDocument else { return }
        if owner.linkPreview.activePreview != nil, !owner.linkPreview.isPointerInsideCard {
            owner.linkPreview.dismiss()
        }
        guard PDFLinkPreviewController.resolveInternalLink(at: point, in: self, document: document) != nil,
              let beforeSnapshot = owner.captureJumpSnapshot()
        else { return }
        let beforePage = currentPage
        let beforeOrigin = nativeScrollView?.contentView.bounds.origin ?? .zero
        DispatchQueue.main.async { [weak self, weak owner] in
            guard let self, let owner, owner.isActive else { return }
            let afterOrigin = nativeScrollView?.contentView.bounds.origin ?? .zero
            let moved = currentPage !== beforePage
                || hypot(afterOrigin.x - beforeOrigin.x, afterOrigin.y - beforeOrigin.y) > 4
            if moved {
                owner.commitRecordedJump(beforeSnapshot)
            }
        }
    }

    @objc private func fitPageCommand(_: Any?) {
        owner?.fitPage()
    }

    @objc private func fitWidthCommand(_: Any?) {
        owner?.fitWidth()
    }

    @objc private func fitTextCommand(_: Any?) {
        owner?.fitTextColumn()
    }

    @objc private func openNavigatorCommand(_: Any?) {
        owner?.openNavigator()
    }

    @objc private func actualSizeCommand(_: Any?) {
        owner?.showActualSize()
    }

    @objc private func printDocument(_: Any?) {
        owner?.printDocument()
    }

    @objc private func rotateLeftCommand(_: Any?) {
        owner?.rotateLeft()
    }

    @objc private func rotateRightCommand(_: Any?) {
        owner?.rotateRight()
    }

    func buildContextMenu() -> NSMenu {
        let menu = NSMenu()
        struct Command {
            let title: String
            let action: Selector
            let enabled: Bool
            init(_ title: String, _ action: Selector, _ enabled: Bool) {
                self.title = title
                self.action = action
                self.enabled = enabled
            }
        }
        let commands: [Command] = [
            Command(OneViewL10n.string("menu.edit.copy"), #selector(copy(_:)), owner?.canCopy == true),
            Command(OneViewL10n.string("menu.edit.find"), #selector(performTextFinderAction(_:)), true),
            Command(OneViewL10n.string("pdf.go_to_page_or_section"), #selector(openNavigatorCommand(_:)), true),
            Command(OneViewL10n.string("pdf.fit_page"), #selector(fitPageCommand(_:)), true),
            Command(OneViewL10n.string("pdf.fit_width"), #selector(fitWidthCommand(_:)), true),
            Command(OneViewL10n.string("pdf.fit_text"), #selector(fitTextCommand(_:)), true),
            Command("100%", #selector(actualSizeCommand(_:)), true),
            Command(OneViewL10n.string("menu.view.zoom_in"), #selector(zoomIn(_:)), true),
            Command(OneViewL10n.string("menu.view.zoom_out"), #selector(zoomOut(_:)), true),
            Command(OneViewL10n.string("menu.view.rotate_left"), #selector(rotateLeftCommand(_:)), true),
            Command(OneViewL10n.string("menu.view.rotate_right"), #selector(rotateRightCommand(_:)), true),
            Command(OneViewL10n.string("pdf.previous_page"), #selector(goToPreviousPage(_:)), canGoToPreviousPage),
            Command(OneViewL10n.string("pdf.next_page"), #selector(goToNextPage(_:)), canGoToNextPage),
            Command(OneViewL10n.string("pdf.back"), #selector(goBack(_:)), owner?.canGoBack == true),
            Command(OneViewL10n.string("pdf.forward"), #selector(goForward(_:)), owner?.canGoForward == true),
            Command(OneViewL10n.string("pdf.print"), #selector(printDocument(_:)), document?.allowsPrinting == true),
        ]
        menu.autoenablesItems = false
        for command in commands {
            let item = NSMenuItem(title: command.title, action: command.action, keyEquivalent: "")
            item.target = self
            item.isEnabled = command.enabled
            menu.addItem(item)
        }
        return menu
    }
}
