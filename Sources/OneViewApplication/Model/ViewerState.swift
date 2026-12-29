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
        case changedRaster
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
        let effectiveMaxPixelSize: Int
        private let requestedMaxPixelSize: Int?
        private let isAtResolutionLimit: Bool

        init(assetID: URL, decoded: RasterDecode, requestedMaxPixelSize: Int? = nil) {
            self.assetID = assetID
            frameIndex = decoded.frameIndex
            effectiveMaxPixelSize = decoded.effectiveMaxPixelSize
            // A navigation preview may have been produced for a smaller viewport.
            // Only a completed refinement or playback request owns its requested tier.
            self.requestedMaxPixelSize = requestedMaxPixelSize
            isAtResolutionLimit = decoded.isAtResolutionLimit
        }

        func covers(assetID: URL, frameIndex: Int, maxPixelSize: Int) -> Bool {
            self.assetID == assetID
                && self.frameIndex == frameIndex
                && (isAtResolutionLimit || max(effectiveMaxPixelSize, requestedMaxPixelSize ?? 0) >= maxPixelSize)
        }
    }

    enum State {
        case empty
        case presented(ImageAsset, PreparedPresentation)
        case failed(ImageAsset, String)

        var asset: ImageAsset? {
            switch self {
            case let .presented(asset, _), let .failed(asset, _): asset
            case .empty: nil
            }
        }
    }

    struct PresentationHandoff {
        let assetID: URL
        let presentationSessionID: UUID
        var previousState: State
        let stateToDisplayInterval: OSSignpostIntervalState
        var refinementDemand: Int?
    }
}
