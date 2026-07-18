import Foundation

enum MediaPresentationID: Equatable {
    case asset(URL)
    case page(assetID: URL, index: Int)

    var assetID: URL {
        switch self {
        case let .asset(url): url
        case let .page(assetID, _): assetID
        }
    }

    init(asset: ImageAsset) {
        self = .asset(asset.id)
    }

    init(asset: ImageAsset, decoded: DecodedImage) {
        self = decoded.isPaginated
            ? .page(assetID: asset.id, index: decoded.frameIndex)
            : .asset(asset.id)
    }
}
