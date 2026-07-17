import Foundation

extension ViewerModel {
    enum LoadPresentation {
        case loading
        case navigation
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
        case loading(ImageAsset)
        case ready(ImageAsset, DecodedImage)
        case video(ImageAsset, VideoPlaybackController)
        case text(ImageAsset, EditableTextDocument)
        case failed(ImageAsset, String)
    }
}
