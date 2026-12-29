import AppKit
import OneView

extension ViewerModel {
    var selectedAsset: ImageAsset? {
        guard let selectedIndex, catalog.indices.contains(selectedIndex) else { return nil }
        return catalog[selectedIndex]
    }

    var navigableFrameCount: Int {
        guard case let .presented(asset, presentation) = state else { return 1 }
        // A pending file must not disable commands on the still-visible PDF.
        // Unlike raster frames, its page changes never load the selected asset.
        if case let .pdf(pdf) = presentation {
            return pdf.pageCount
        }
        guard selectedAsset?.id == asset.id else { return 1 }
        if let pagination = presentation.capabilities.pagination {
            return pagination.count
        }
        if case let .discreteFrames(count)? = presentation.capabilities.playback {
            return count
        }
        return 1
    }

    var frameIndex: Int {
        if case let .presented(_, .pdf(pdf)) = state {
            return pdf.pageIndex
        }
        guard case let .presented(_, .raster(presentation)) = state else { return 0 }
        if case .animation = presentation.container.temporalModel {
            return presentation.playbackSession.frameIndex
        }
        return presentation.frame.index
    }

    var frameCount: Int {
        navigableFrameCount
    }

    func presentOpenPanel(inCurrentWindow: Bool = false) {
        let panel = NSOpenPanel()
        panel.title = OneViewL10n.string("viewer.open.title")
        panel.prompt = OneViewL10n.string("viewer.open.prompt")
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        let selection = OpenPanelSelection(viewer: self)
        panel.delegate = selection
        let response = panel.runModal()
        selection.finish(opening: response == .OK)
        panel.delegate = nil
        if response == .OK {
            if inCurrentWindow {
                open(panel.urls)
            } else {
                openFromUserInterface(panel.urls)
            }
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
        selectFrame(navigationFrameIndex - 1, pausesAnimation: true)
    }

    func showNextFrame() {
        guard canShowNextFrame else { return }
        selectFrame(navigationFrameIndex + 1, pausesAnimation: true)
    }

    func showFrame(at index: Int) {
        selectFrame(index, pausesAnimation: true)
    }

    var canShowPrevious: Bool {
        guard let selectedIndex else { return false }
        return selectedIndex > 0
    }

    var canShowNext: Bool {
        guard let selectedIndex else { return false }
        return selectedIndex + 1 < catalog.count
    }

    var navigationFrameIndex: Int {
        if case let .pdf(pdf) = committedPresentation {
            return pdf.pageIndex
        }
        return rasterTargetFrameIndex
    }

    var canShowPreviousFrame: Bool {
        navigationFrameIndex > 0
    }

    var canShowNextFrame: Bool {
        navigationFrameIndex + 1 < navigableFrameCount
    }

    var canTogglePlayback: Bool {
        committedPresentation?.capabilities.playback != nil
    }

    var canSaveTextDocument: Bool {
        if strandedDocument != nil { return true }
        guard let presentation = currentTextPresentation, let document = presentation.document else { return false }
        return document.isModified || presentation.inputState.isEditingDocument
    }

    var committedPresentation: PreparedPresentation? {
        guard case let .presented(_, presentation) = state else { return nil }
        return presentation
    }

    func handlePrimaryMediaClick() {
        guard preferences.singleClickTogglesChrome else { return }
        toggleChrome()
    }

    func selectAssetAfterSaving(at index: Int) {
        guard catalog.indices.contains(index) else { return }
        let targetID = catalog[index].presentationSessionID
        transitionAfterSavingCurrentDocument { [weak self] in
            guard let self,
                  let targetIndex = catalog.firstIndex(where: { $0.presentationSessionID == targetID })
            else { return }
            rememberCurrentPage()
            pendingNavigationHeaderHint = true
            activateSelection(at: targetIndex)
        }
    }

    func activateSelection(
        at index: Int,
        presentation: LoadPresentation = .navigation,
        svgOpening: SVGOpeningRequest? = nil
    ) {
        guard catalog.indices.contains(index) else { return }
        rememberOpeningOrigin()
        publishSelectedIndex(index)
        neighborPrefetch.prepareVisibleLoad(of: catalog[index].id)
        resetFrames()
        restoreRememberedPage(for: catalog[index].id)
        loadSelected(presentation: presentation, svgOpening: svgOpening)
    }

    func rememberCurrentPage() {
        guard case let .presented(asset, presentation) = state,
              presentation.capabilities.pagination != nil
        else { return }
        if case let .pdf(pdf) = presentation {
            pdf.saveReadingPosition()
        } else {
            pageMemory.remember(frameTargetIndex, for: asset.id)
        }
    }

    func restoreRememberedPage(for assetID: URL) {
        guard let page = pageMemory.page(for: assetID), page > 0 else { return }
        frameTargetIndex = page
        pageTargetIndex = page
    }
}

/// Selection can precede permission to read the file. Only its advertised
/// format is used here. The regular resolver still verifies the actual bytes.
@MainActor
private final class OpenPanelSelection: NSObject, NSOpenSavePanelDelegate {
    private weak var viewer: ViewerModel?
    private var preparation: Task<Void, Never>?
    private var reservation: UUID?

    init(viewer: ViewerModel) {
        self.viewer = viewer
    }

    func panelSelectionDidChange(_ sender: Any?) {
        guard let url = (sender as? NSOpenPanel)?.urls.first, url.isFileURL,
              SupportedFormatsCatalog.definition(for: url.pathExtension)?.runtimeHint == .svg
        else {
            finish(opening: false)
            return
        }
        guard preparation == nil else { return }
        preparation = Task(priority: .utility) { [weak self] in
            guard let viewer = self?.viewer, !Task.isCancelled else { return }
            let id = await viewer.candidateFactory.anticipateSVG(scriptPolicy: viewer.preferences.svgScriptPolicy)
            self?.reservation = id
        }
    }

    func finish(opening: Bool) {
        preparation?.cancel()
        preparation = nil
        if !opening, let reservation { viewer?.candidateFactory.cancelSVGPreparation(reservation) }
        reservation = nil
    }
}
