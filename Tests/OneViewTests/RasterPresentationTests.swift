import CoreGraphics
@testable import OneView
import Testing

struct RasterPresentationTests {
    @Test func containerMeaningDoesNotDependOnOneFrameDuration() throws {
        let image = try makePixel()
        let pages = RasterDecode(
            image: image,
            sourceGeometry: .pixels(CGSize(width: 1, height: 1)),
            formatName: "TIFF",
            frameIndex: 0,
            frameCount: 2,
            frameDuration: 0.2,
            temporalModel: .pages(count: 2)
        )
        let animation = RasterDecode(
            image: image,
            sourceGeometry: .pixels(CGSize(width: 1, height: 1)),
            formatName: "GIF",
            frameIndex: 0,
            frameCount: 2,
            frameDuration: nil,
            temporalModel: .animation(RasterFrameTimeline(count: 2))
        )

        #expect(pages.isPaginated)
        #expect(!pages.isAnimated)
        #expect(animation.isAnimated)
        #expect(!animation.isPaginated)
    }

    private func makePixel() throws -> CGImage {
        let context = try #require(CGContext(
            data: nil,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        return try #require(context.makeImage())
    }
}
