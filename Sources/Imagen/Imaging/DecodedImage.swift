import CoreGraphics
import Foundation

struct DecodedImage: @unchecked Sendable {
    let image: CGImage
    let sourcePixelSize: CGSize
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
