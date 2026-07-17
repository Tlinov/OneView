import CoreGraphics
import Foundation

struct DecodedImage: @unchecked Sendable {
    let image: CGImage
    let sourcePixelSize: CGSize
    let formatName: String
    let frameCount: Int
    let colorProfile: String?
    let decoderName: String
}
