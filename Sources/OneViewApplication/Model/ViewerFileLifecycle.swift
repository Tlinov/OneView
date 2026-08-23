import Foundation
import OneView

extension ViewerModel {
    func canManageFile(_ asset: ImageAsset) -> Bool {
        guard let selectedIndex, catalog.indices.contains(selectedIndex) else { return false }
        return catalog[selectedIndex].id == asset.id
    }

    func prepareForFileMutation(_ asset: ImageAsset) async -> Bool {
        guard canManageFile(asset) else { return false }
        if case let .presented(visibleAsset, .text(presentation)) = state {
            if visibleAsset.id == asset.id {
                guard let document = presentation.document else { return false }
                let saved = await document.flush()
                guard saved else { return false }
            }
        }
        return canManageFile(asset)
    }

    @discardableResult
    func acceptMovedFile(_ asset: ImageAsset, to destinationURL: URL) -> Bool {
        guard canManageFile(asset) else { return false }
        return acceptSelectedAssetMoved(to: destinationURL)
    }
}
