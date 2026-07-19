import AppKit

extension ViewerModel {
    var frameIndex: Int {
        visibleDecoded?.frameIndex ?? 0
    }

    var frameCount: Int {
        visibleDecoded?.frameCount ?? 1
    }

    var isAnimated: Bool {
        visibleDecoded?.isAnimated ?? false
    }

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
        frameTargetIndex > 0
    }

    var canShowNextFrame: Bool {
        frameTargetIndex + 1 < navigableFrameCount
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

    private var visibleDecoded: DecodedImage? {
        guard case let .ready(_, decoded) = state else { return nil }
        return decoded
    }
}
