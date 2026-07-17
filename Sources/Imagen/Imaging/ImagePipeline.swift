import Foundation

actor ImagePipeline {
    private struct InFlightDecode {
        let id: UUID
        let task: Task<DecodedImage, Error>
    }

    private let decoders: [any ImageDecoder]
    private let cache = NSCache<NSString, DecodedImageBox>()
    private var inFlight: [String: InFlightDecode] = [:]

    init(decoders: [any ImageDecoder] = [
        PDFImageDecoder(),
        ImageIOImageDecoder(),
        QuickLookImageDecoder(),
    ]) {
        self.decoders = decoders
        cache.countLimit = 64
        cache.totalCostLimit = 280 * 1024 * 1024
    }

    func decode(_ asset: ImageAsset, frameIndex: Int, maxPixelSize: Int) async throws -> DecodedImage {
        let key = cacheKey(asset: asset, frameIndex: frameIndex, maxPixelSize: maxPixelSize)
        if let cached = cache.object(forKey: key as NSString) {
            return cached.value
        }

        let decode = inFlight[key] ?? startDecode(
            url: asset.url,
            frameIndex: frameIndex,
            maxPixelSize: maxPixelSize,
            key: key
        )
        do {
            let decoded = try await decode.task.value
            if inFlight[key]?.id == decode.id {
                inFlight[key] = nil
                let cost = decoded.image.bytesPerRow * decoded.image.height
                cache.setObject(DecodedImageBox(decoded), forKey: key as NSString, cost: cost)
            }
            return decoded
        } catch {
            if inFlight[key]?.id == decode.id {
                inFlight[key] = nil
            }
            throw error
        }
    }

    func prefetch(
        _ asset: ImageAsset,
        frameIndex: Int = 0,
        maxPixelSize: Int = ImageRenderPolicy.prefetchMaxPixelSize
    ) async {
        _ = try? await decode(asset, frameIndex: frameIndex, maxPixelSize: maxPixelSize)
    }

    func cachedPreview(_ asset: ImageAsset, frameIndex: Int = 0) -> DecodedImage? {
        let key = cacheKey(
            asset: asset,
            frameIndex: frameIndex,
            maxPixelSize: ImageRenderPolicy.prefetchMaxPixelSize
        )
        return cache.object(forKey: key as NSString)?.value
    }

    private func startDecode(
        url: URL,
        frameIndex: Int,
        maxPixelSize: Int,
        key: String
    ) -> InFlightDecode {
        let decode = InFlightDecode(
            id: UUID(),
            task: Task.detached { [decoders] in
                var lastError: Error = ImageDecodingError.unsupported
                for decoder in decoders where decoder.canDecode(url) {
                    do {
                        return try await decoder.decode(
                            url,
                            frameIndex: frameIndex,
                            maxPixelSize: maxPixelSize
                        )
                    } catch {
                        lastError = error
                    }
                }
                throw lastError
            }
        )
        inFlight[key] = decode
        return decode
    }

    private func cacheKey(asset: ImageAsset, frameIndex: Int, maxPixelSize: Int) -> String {
        "\(asset.url.path)|\(asset.modifiedAt?.timeIntervalSince1970 ?? 0)|\(frameIndex)|\(maxPixelSize)"
    }
}

private final class DecodedImageBox: @unchecked Sendable {
    let value: DecodedImage
    init(_ value: DecodedImage) {
        self.value = value
    }
}
