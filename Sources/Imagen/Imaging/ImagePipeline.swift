import Foundation

actor ImagePipeline {
    private struct InFlightDecode {
        let id: UUID
        let task: Task<DecodedImage, Error>
        var consumers: Set<UUID>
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

        let consumerID = UUID()
        let decode = acquireDecode(
            url: asset.url,
            frameIndex: frameIndex,
            maxPixelSize: maxPixelSize,
            key: key,
            consumerID: consumerID
        )
        return try await withTaskCancellationHandler {
            do {
                let decoded = try await decode.task.value
                try Task.checkCancellation()
                completeDecode(
                    decoded,
                    key: key,
                    decodeID: decode.id,
                    consumerID: consumerID
                )
                return decoded
            } catch {
                if Task.isCancelled {
                    releaseConsumer(
                        key: key,
                        decodeID: decode.id,
                        consumerID: consumerID
                    )
                } else {
                    failDecode(key: key, decodeID: decode.id)
                }
                throw error
            }
        } onCancel: {
            Task {
                await self.releaseConsumer(
                    key: key,
                    decodeID: decode.id,
                    consumerID: consumerID
                )
            }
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

    private func acquireDecode(
        url: URL,
        frameIndex: Int,
        maxPixelSize: Int,
        key: String,
        consumerID: UUID
    ) -> InFlightDecode {
        if var decode = inFlight[key] {
            decode.consumers.insert(consumerID)
            inFlight[key] = decode
            return decode
        }

        let decode = InFlightDecode(
            id: UUID(),
            task: Task.detached { [decoders] in
                var lastError: Error = ImageDecodingError.unsupported
                for decoder in decoders {
                    try Task.checkCancellation()
                    do {
                        let decoded = try await decoder.decode(
                            url,
                            frameIndex: frameIndex,
                            maxPixelSize: maxPixelSize
                        )
                        try Task.checkCancellation()
                        return decoded
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        lastError = error
                    }
                }
                throw lastError
            },
            consumers: [consumerID]
        )
        inFlight[key] = decode
        return decode
    }

    private func completeDecode(
        _ decoded: DecodedImage,
        key: String,
        decodeID: UUID,
        consumerID: UUID
    ) {
        guard let decode = inFlight[key], decode.id == decodeID,
              decode.consumers.contains(consumerID)
        else { return }
        inFlight[key] = nil
        let cost = decoded.image.bytesPerRow * decoded.image.height
        cache.setObject(DecodedImageBox(decoded), forKey: key as NSString, cost: cost)
    }

    private func failDecode(key: String, decodeID: UUID) {
        guard inFlight[key]?.id == decodeID else { return }
        inFlight[key] = nil
    }

    private func releaseConsumer(key: String, decodeID: UUID, consumerID: UUID) {
        guard var decode = inFlight[key], decode.id == decodeID,
              decode.consumers.remove(consumerID) != nil
        else { return }
        if decode.consumers.isEmpty {
            inFlight[key] = nil
            decode.task.cancel()
        } else {
            inFlight[key] = decode
        }
    }

    private func cacheKey(asset: ImageAsset, frameIndex: Int, maxPixelSize: Int) -> String {
        "\(asset.url.path)|\(fileFingerprint(at: asset.url))|\(frameIndex)|\(maxPixelSize)"
    }

    private func fileFingerprint(at url: URL) -> String {
        let targetURL = url.standardizedFileURL.resolvingSymlinksInPath()
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: targetURL.path) else {
            return "missing"
        }
        let modifiedAt = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let size = (attributes[.size] as? NSNumber)?.uint64Value ?? 0
        let fileNumber = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
        return "\(targetURL.path)|\(modifiedAt)|\(size)|\(fileNumber)"
    }
}

private final class DecodedImageBox: @unchecked Sendable {
    let value: DecodedImage
    init(_ value: DecodedImage) {
        self.value = value
    }
}
