import AppKit
import Foundation
import QuickLookThumbnailing

struct QuickLookImageDecoder: ImageDecoder {
    let name = "Quick Look"

    func canDecode(_: URL) -> Bool {
        true
    }

    func decode(_ url: URL, maxPixelSize: Int) async throws -> DecodedImage {
        let size = CGSize(width: maxPixelSize, height: maxPixelSize)
        let request = QLThumbnailGenerator.Request(
            fileAt: url,
            size: size,
            scale: 1,
            representationTypes: .thumbnail
        )
        let representation = try await QLThumbnailGenerator.shared.generateBestRepresentation(for: request)
        let image = representation.cgImage

        return DecodedImage(
            image: image,
            sourcePixelSize: CGSize(width: image.width, height: image.height),
            formatName: url.pathExtension.uppercased(),
            frameCount: 1,
            colorProfile: nil,
            decoderName: name
        )
    }
}
