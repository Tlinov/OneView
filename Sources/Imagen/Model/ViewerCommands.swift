import AppKit

extension ViewerModel {
    var selectedAsset: ImageAsset? {
        guard let selectedIndex, catalog.indices.contains(selectedIndex) else { return nil }
        return catalog[selectedIndex]
    }

    var navigableFrameCount: Int {
        guard case let .presented(asset, presentation) = state,
              selectedAsset?.id == asset.id
        else { return 1 }
        switch presentation {
        case let .raster(raster):
            return raster.container.frameCount
        case let .pdf(pdf):
            return pdf.pageCount
        case .svg, .video, .text, .systemPreview:
            return 1
        }
    }

    var frameIndex: Int {
        if case let .presented(_, .pdf(pdf)) = state { return pdf.pageIndex }
        guard let visibleDecoded else { return 0 }
        return visibleDecoded.isAnimated ? animation.frameIndex : visibleDecoded.frameIndex
    }

    var frameCount: Int {
        navigableFrameCount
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
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK {
            open(panel.urls)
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
        guard case let .presented(_, .text(document)) = state else { return }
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
        if case .presented(_, .text) = state { return false }
        return true
    }

    var canShowPreviousFrame: Bool {
        frameTargetIndex > 0
    }

    var canShowNextFrame: Bool {
        frameTargetIndex + 1 < navigableFrameCount
    }

    var canTogglePlayback: Bool {
        committedPresentation?.capabilities.playback != nil
    }

    var canSaveTextDocument: Bool {
        guard case let .presented(_, .text(document)) = state else { return false }
        return document.isModified
    }

    private var visibleDecoded: RasterDecode? {
        guard case let .presented(_, .raster(presentation)) = state else { return nil }
        return presentation.decode
    }

    var committedPresentation: PreparedPresentation? {
        guard case let .presented(_, presentation) = state else { return nil }
        return presentation
    }

    func toggleChrome() {
        showsChrome.toggle()
    }

    func handlePrimaryMediaClick() {
        guard preferences.singleClickTogglesChrome else { return }
        toggleChrome()
    }

    func selectAssetAfterSaving(at index: Int) {
        guard catalog.indices.contains(index) else { return }
        let targetID = catalog[index].id
        transitionAfterSavingCurrentDocument { [weak self] in
            guard let self,
                  let targetIndex = catalog.firstIndex(where: { $0.id == targetID })
            else { return }
            rememberCurrentPage()
            activateSelection(at: targetIndex)
        }
    }

    func activateSelection(
        at index: Int,
        presentation: LoadPresentation = .navigation
    ) {
        guard catalog.indices.contains(index) else { return }
        selectedIndex = index
        neighborPrefetch.prepareVisibleLoad(of: catalog[index].id)
        resetFrames()
        restoreRememberedPage(for: catalog[index].id)
        loadSelected(presentation: presentation)
    }

    func rememberCurrentPage() {
        guard case let .presented(asset, presentation) = state,
              presentation.capabilities.pagination != nil
        else { return }
        pageMemory.remember(frameTargetIndex, for: asset.id)
    }

    func restoreRememberedPage(for assetID: URL) {
        guard let page = pageMemory.page(for: assetID), page > 0 else { return }
        frameTargetIndex = page
        pageTargetIndex = page
    }
}
