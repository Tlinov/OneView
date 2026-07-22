import AppKit

extension ViewerModel {
    var frameIndex: Int {
        guard let visibleDecoded else { return 0 }
        return visibleDecoded.isAnimated ? animation.frameIndex : visibleDecoded.frameIndex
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

    func showPrevious() {
        guard let selectedIndex, selectedIndex > 0 else { return }
        selectAssetAfterSaving(at: selectedIndex - 1)
    }

    func showNext() {
        guard let selectedIndex, selectedIndex + 1 < catalog.count else { return }
        selectAssetAfterSaving(at: selectedIndex + 1)
    }

    func showPreviousFrame() {
        guard canShowPreviousFrame else { return }
        selectFrame(frameTargetIndex - 1, pausesAnimation: true)
    }

    func showNextFrame() {
        guard canShowNextFrame else { return }
        selectFrame(frameTargetIndex + 1, pausesAnimation: true)
    }

    func showFrame(at index: Int) {
        selectFrame(index, pausesAnimation: true)
    }

    func saveTextDocument() {
        guard case let .text(_, document) = state else { return }
        document.save()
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

    var selectedAsset: ImageAsset? {
        guard let selectedIndex, catalog.indices.contains(selectedIndex) else { return nil }
        return catalog[selectedIndex]
    }
}
