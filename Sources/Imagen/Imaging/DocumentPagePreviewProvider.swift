import CoreGraphics

struct DocumentPagePreviewProvider {
    typealias Thumbnailer = @Sendable (CGImage, Int) -> CGImage?

    private let pipeline: ImagePipeline
    private let thumbnailer: Thumbnailer

    init(
        pipeline: ImagePipeline,
        thumbnailer: @escaping Thumbnailer = Self.thumbnail
    ) {
        self.pipeline = pipeline
        self.thumbnailer = thumbnailer
    }

    func image(
        for asset: ImageAsset,
        at index: Int,
        maxPixelSize: Int
    ) async -> CGImage? {
        guard index >= 0 else { return nil }
        let demand = max(maxPixelSize, 1)
        let decoded = try? await pipeline.decode(
            asset,
            frameIndex: index,
            maxPixelSize: demand,
            priority: .utility
        )
        guard let decoded, !Task.isCancelled else { return nil }
        let pixelLimit = demand
        guard max(decoded.image.width, decoded.image.height) > pixelLimit else {
            return decoded.image
        }
        let worker = Task.detached(priority: .utility) { [thumbnailer] in
            guard !Task.isCancelled else { return nil as CGImage? }
            let image = thumbnailer(decoded.image, pixelLimit)
            return Task.isCancelled ? nil : image
        }
        let image = await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
        return Task.isCancelled ? nil : image
    }

    private static func thumbnail(_ image: CGImage, maxPixelSize: Int) -> CGImage? {
        let sourceSize = CGSize(width: image.width, height: image.height)
        guard max(sourceSize.width, sourceSize.height) > CGFloat(maxPixelSize) else {
            return image
        }
        let target = ImageRenderPolicy.constrainedSize(
            source: sourceSize,
            maxPixelSize: maxPixelSize
        )
        let width = max(Int(target.width.rounded(.down)), 1)
        let height = max(Int(target.height.rounded(.down)), 1)
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil,
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}
