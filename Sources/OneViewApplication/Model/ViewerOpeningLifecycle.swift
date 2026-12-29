import Combine
import Foundation
import OneView

extension ViewerModel {
    func rememberOpeningOrigin() {
        guard openingOrigin == nil else { return }
        let rasterFrameIndex: Int? = if case .raster = committedPresentation { frameTargetIndex } else { nil }
        openingOrigin = OpeningOrigin(
            catalog: catalog,
            selectedIndex: selectedIndex,
            browsingSessionID: browsingSessionID,
            catalogScope: catalogScope,
            rasterFrameIndex: rasterFrameIndex
        )
    }

    func cancelOpening() {
        // Drop the reveal request before rollback publishes the previous file.
        pending.cancelled.send()
        loadingTask?.cancel()
        loadingTask = nil
        pendingNavigationHeaderHint = false
        operationEpoch &+= 1
        cancelCatalogDiscovery()
        pdfPasswordPrompt.cancel()
        cancelUnconsumedPresentationHandoff()
        if let pendingCandidate { presentationRetirement.retire(pendingCandidate) }
        publishPendingCandidate(nil)
        publishPendingAsset(nil)
        publishReplacementFailure(nil)
        restoreOpeningOrigin()
        currentTextPresentation?.endEditTransition(allowsEditing: true)
    }

    func openFromUserInterface(_ urls: [URL]) {
        let fileURLs = urls.filter(\.isFileURL).map(\.standardizedFileURL)
        guard !fileURLs.isEmpty else { return }
        if let openFilesHandler {
            openFilesHandler(fileURLs)
        } else {
            open(fileURLs)
        }
    }

    func makeSiblingViewer() -> ViewerModel {
        let sibling = ViewerModel(
            pipeline: pipeline,
            presentationResolver: presentationResolver,
            catalogDiscovery: catalogDiscovery,
            preferences: preferences,
            sourceRepository: sourceRepository,
            candidateFactory: candidateFactory,
            documentOpened: documentOpened
        )
        sibling.openFilesHandler = openFilesHandler
        sibling.draftStore = draftStore
        return sibling
    }
}
