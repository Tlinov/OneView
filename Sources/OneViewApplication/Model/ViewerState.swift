import Foundation
import OneView
import OSLog

extension ViewerModel {
    struct ReplacementFailure {
        let asset: ImageAsset
        let message: String
    }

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

    struct CompletedImageDemand: Equatable {
        let assetID: URL
        let frameIndex: Int
        let maxPixelSize: Int

        init(_ request: ImageRequest) {
            assetID = request.assetID
            frameIndex = request.frameIndex
            maxPixelSize = request.maxPixelSize
        }

        init(assetID: URL, frameIndex: Int, maxPixelSize: Int) {
            self.assetID = assetID
            self.frameIndex = frameIndex
            self.maxPixelSize = maxPixelSize
        }

        func covers(assetID: URL, frameIndex: Int, maxPixelSize: Int) -> Bool {
            self.assetID == assetID
                && self.frameIndex == frameIndex
                && self.maxPixelSize >= maxPixelSize
        }
    }

    enum State {
        case empty
        case presented(ImageAsset, PreparedPresentation)
        case failed(ImageAsset, String)
    }

    struct PresentationHandoff {
        let assetID: URL
        let presentationSessionID: UUID
        var previousState: State
        let stateToDisplayInterval: OSSignpostIntervalState
        var refinementDemand: Int?
    }
}
