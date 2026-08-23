import Foundation

package struct MediaPresentationID: Equatable {
    package let assetID: URL
    package let presentationSessionID: UUID
    package let pageIndex: Int?

    package static func asset(_ assetID: URL) -> MediaPresentationID {
        MediaPresentationID(
            assetID: assetID,
            presentationSessionID: UUID(),
            pageIndex: nil
        )
    }

    private init(assetID: URL, presentationSessionID: UUID, pageIndex: Int?) {
        self.assetID = assetID
        self.presentationSessionID = presentationSessionID
        self.pageIndex = pageIndex
    }

    package init(asset: ImageAsset) {
        assetID = asset.id
        presentationSessionID = asset.presentationSessionID
        pageIndex = nil
    }

    package init(asset: ImageAsset, raster: RasterPresentation) {
        assetID = asset.id
        presentationSessionID = asset.presentationSessionID
        pageIndex = raster.container.isPaginated ? raster.frame.index : nil
    }
}
