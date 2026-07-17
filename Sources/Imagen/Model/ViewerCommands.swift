import AppKit

extension ViewerModel {
    func presentOpenPanel() {
        let panel = NSOpenPanel()
        panel.title = "Открыть файл"
        panel.prompt = "Открыть"
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            open(url)
        }
    }

    func saveTextDocument() {
        guard case let .text(_, document) = state else { return }
        document.save()
    }

    func revealInFinder(_ asset: ImageAsset) {
        NSWorkspace.shared.activateFileViewerSelecting([asset.url])
    }

    var canShowPrevious: Bool {
        guard let selectedIndex else { return false }
        return selectedIndex > 0
    }

    var canShowNext: Bool {
        guard let selectedIndex else { return false }
        return selectedIndex + 1 < catalog.count
    }

    var allowsMediaArrowShortcuts: Bool {
        if case .text = state { return false }
        return true
    }

    var canShowPreviousFrame: Bool {
        frameIndex > 0
    }

    var canShowNextFrame: Bool {
        frameIndex + 1 < frameCount
    }

    var canTogglePlayback: Bool {
        if case .video = state {
            return true
        }
        return isAnimated
    }

    var canSaveTextDocument: Bool {
        guard case let .text(_, document) = state else { return false }
        return document.isModified
    }
}
