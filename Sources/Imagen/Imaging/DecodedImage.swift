import CoreGraphics
import Foundation

struct DecodedImage: @unchecked Sendable {
    let image: CGImage
    let sourceGeometry: ImageSourceGeometry
    let formatName: String
    let frameIndex: Int
    let frameCount: Int
    let frameDuration: TimeInterval?

    var isAnimated: Bool {
        frameCount > 1 && frameDuration != nil
    }

    var isPaginated: Bool {
        frameCount > 1 && !isAnimated
    }
}

extension DecodedImage {
    func replacingSourceGeometry(_ sourceGeometry: ImageSourceGeometry) -> DecodedImage {
        DecodedImage(
            image: image,
            sourceGeometry: sourceGeometry,
            formatName: formatName,
            frameIndex: frameIndex,
            frameCount: frameCount,
            frameDuration: frameDuration
        )
    }
}
