import Foundation

struct MediaPresentationID: Equatable {
    let assetID: URL
    let presentationSessionID: UUID
    let pageIndex: Int?

    static func asset(_ assetID: URL) -> MediaPresentationID {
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

    init(asset: ImageAsset) {
        assetID = asset.id
        presentationSessionID = asset.presentationSessionID
        pageIndex = nil
    }

    init(asset: ImageAsset, raster: RasterPresentation) {
        assetID = asset.id
        presentationSessionID = asset.presentationSessionID
        pageIndex = raster.container.isPaginated ? raster.frame.index : nil
    }
}
