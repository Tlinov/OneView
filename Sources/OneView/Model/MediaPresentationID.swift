import Foundation

package struct MediaPresentationID: Equatable {
    package let assetID: URL
    package let presentationSessionID: UUID
    package let pageIndex: Int?
    package let quarterTurns: Int

    package static func asset(_ assetID: URL) -> MediaPresentationID {
        MediaPresentationID(
            assetID: assetID,
            presentationSessionID: UUID(),
            pageIndex: nil,
            quarterTurns: 0
        )
    }

    private init(
        assetID: URL,
        presentationSessionID: UUID,
        pageIndex: Int?,
        quarterTurns: Int
    ) {
        self.assetID = assetID
        self.presentationSessionID = presentationSessionID
        self.pageIndex = pageIndex
        self.quarterTurns = ((quarterTurns % 4) + 4) % 4
    }

    package init(asset: ImageAsset) {
        assetID = asset.id
        presentationSessionID = asset.presentationSessionID
        pageIndex = nil
        quarterTurns = 0
    }

    package init(asset: ImageAsset, raster: RasterPresentation) {
        assetID = asset.id
        presentationSessionID = asset.presentationSessionID
        pageIndex = raster.container.isPaginated ? raster.frame.index : nil
        quarterTurns = 0
    }

    package func rotated(quarterTurns: Int) -> MediaPresentationID {
        MediaPresentationID(
            assetID: assetID,
            presentationSessionID: presentationSessionID,
            pageIndex: pageIndex,
            quarterTurns: quarterTurns
        )
    }
}
