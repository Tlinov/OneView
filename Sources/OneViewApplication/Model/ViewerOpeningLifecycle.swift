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
        loadingTask?.cancel()
        loadingTask = nil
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
}
