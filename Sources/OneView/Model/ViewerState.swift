import Foundation

extension ViewerModel {
    enum LoadPresentation {
        case navigation
        case reload
        case refinement
    }

    struct ImageRequest {
        let id: UUID
        let assetID: URL
        let frameIndex: Int
        let maxPixelSize: Int

        func matches(assetID: URL, frameIndex: Int) -> Bool {
            self.assetID == assetID && self.frameIndex == frameIndex
        }
    }

    enum State {
        case empty
        case presented(ImageAsset, PreparedPresentation)
        case failed(ImageAsset, String)
    }
}
