import Foundation

enum MediaPresentationID: Equatable {
    case asset(URL)
    case page(assetID: URL, index: Int)

    init(asset: ImageAsset) {
        self = .asset(asset.id)
    }

    init(asset: ImageAsset, decoded: DecodedImage) {
        self = decoded.isPaginated
            ? .page(assetID: asset.id, index: decoded.frameIndex)
            : .asset(asset.id)
    }
}
