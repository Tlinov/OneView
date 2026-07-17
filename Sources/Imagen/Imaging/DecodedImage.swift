import CoreGraphics
import Foundation

struct DecodedImage: @unchecked Sendable {
    let image: CGImage
    let sourcePixelSize: CGSize
    let formatName: String
    let frameIndex: Int
    let frameCount: Int
    let frameDuration: TimeInterval?
    let isResolutionIndependent: Bool

    init(
        image: CGImage,
        sourcePixelSize: CGSize,
        formatName: String,
        frameIndex: Int,
        frameCount: Int,
        frameDuration: TimeInterval?,
        isResolutionIndependent: Bool = false
    ) {
        self.image = image
        self.sourcePixelSize = sourcePixelSize
        self.formatName = formatName
        self.frameIndex = frameIndex
        self.frameCount = frameCount
        self.frameDuration = frameDuration
        self.isResolutionIndependent = isResolutionIndependent
    }

    var isAnimated: Bool {
        frameCount > 1 && frameDuration != nil
    }

    var isPaginated: Bool {
        frameCount > 1 && !isAnimated
    }
}
