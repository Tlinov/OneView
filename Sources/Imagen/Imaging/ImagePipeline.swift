import Foundation

actor ImagePipeline {
    private let decoders: [any ImageDecoder]
    private let cache = NSCache<NSString, DecodedImageBox>()

    init(decoders: [any ImageDecoder] = [
        PDFImageDecoder(),
        ImageIOImageDecoder(),
        QuickLookImageDecoder(),
    ]) {
        self.decoders = decoders
        cache.countLimit = 8
        cache.totalCostLimit = 280 * 1024 * 1024
    }

    func decode(_ asset: ImageAsset, maxPixelSize: Int) async throws -> DecodedImage {
        let key = cacheKey(asset: asset, maxPixelSize: maxPixelSize)
        if let cached = cache.object(forKey: key as NSString) {
            return cached.value
        }

        var lastError: Error = ImageDecodingError.unsupported
        for decoder in decoders where decoder.canDecode(asset.url) {
            do {
                let decoded = try await decoder.decode(asset.url, maxPixelSize: maxPixelSize)
                let cost = decoded.image.bytesPerRow * decoded.image.height
                cache.setObject(DecodedImageBox(decoded), forKey: key as NSString, cost: cost)
                return decoded
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    func prefetch(_ asset: ImageAsset) async {
        _ = try? await decode(asset, maxPixelSize: ImageRenderPolicy.prefetchMaxPixelSize)
    }

    func cachedPreview(_ asset: ImageAsset) -> DecodedImage? {
        let key = cacheKey(asset: asset, maxPixelSize: ImageRenderPolicy.prefetchMaxPixelSize)
        return cache.object(forKey: key as NSString)?.value
    }

    private func cacheKey(asset: ImageAsset, maxPixelSize: Int) -> String {
        "\(asset.url.path)|\(asset.modifiedAt?.timeIntervalSince1970 ?? 0)|\(maxPixelSize)"
    }
}

private final class DecodedImageBox: @unchecked Sendable {
    let value: DecodedImage
    init(_ value: DecodedImage) {
        self.value = value
    }
}
