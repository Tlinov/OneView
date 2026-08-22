import Foundation

actor ImagePipeline {
    static let maximumIndexedSourceFrames = 128

    private struct SourceFrameKey: Hashable {
        let source: String
        let frameIndex: Int

        var cacheKeyPrefix: String {
            "\(source)|\(frameIndex)"
        }
    }

    private struct DecodeKey: Hashable {
        let sourceFrame: SourceFrameKey
        let maxPixelSize: Int

        var cacheKey: NSString {
            "\(sourceFrame.cacheKeyPrefix)|\(maxPixelSize)" as NSString
        }
    }

    private struct AcquiredDecode {
        let key: DecodeKey
        let decode: InFlightDecode
    }

    private struct DecodeOutcome {
        let decoded: DecodedImage
        let dominanceSafe: Bool
    }

    private struct DecodeRetry {
        let url: URL
        let requestedKey: DecodeKey
        let consumerID: UUID
        let priority: TaskPriority
    }

    private struct InFlightDecode {
        let id: UUID
        let task: Task<DecodeOutcome, Error>
        var consumers: Set<UUID>
    }

    private let decoders: [any ImageDecoder]
    private let cache = NSCache<NSString, DecodedImageBox>()
    private var cachedTiers: [SourceFrameKey: Set<Int>] = [:]
    private var cacheIndexSequenceBySource: [SourceFrameKey: UInt64] = [:]
    private var cacheIndexSequence: UInt64 = 0
    private var inFlight: [DecodeKey: InFlightDecode] = [:]

    init(decoders: [any ImageDecoder] = [
        PDFImageDecoder(),
        ImageIOImageDecoder(),
        SVGPreviewRenderer(),
        QuickLookImageDecoder(),
    ]) {
        self.decoders = decoders
        cache.countLimit = 64
        cache.totalCostLimit = 280 * 1024 * 1024
    }

    func decode(
        _ asset: ImageAsset,
        frameIndex: Int,
        maxPixelSize: Int,
        priority: TaskPriority? = nil
    ) async throws -> DecodedImage {
        let key = decodeKey(asset: asset, frameIndex: frameIndex, maxPixelSize: maxPixelSize)
        if let cached = cachedDecode(satisfying: key) { return cached }

        return try await resolveDecode(
            url: asset.url,
            requestedKey: key,
            consumerID: UUID(),
            allowsDominatingFlight: true,
            priority: priority ?? Task.currentPriority
        )
    }

    func reload(
        _ asset: ImageAsset,
        frameIndex: Int,
        maxPixelSize: Int,
        priority: TaskPriority? = nil
    ) async throws -> DecodedImage {
        invalidate(asset)
        let key = decodeKey(asset: asset, frameIndex: frameIndex, maxPixelSize: maxPixelSize)
        return try await resolveDecode(
            url: asset.url,
            requestedKey: key,
            consumerID: UUID(),
            allowsDominatingFlight: false,
            priority: priority ?? Task.currentPriority
        )
    }

    func prefetch(
        _ asset: ImageAsset,
        frameIndex: Int = 0,
        maxPixelSize: Int = ImageRenderPolicy.prefetchMaxPixelSize
    ) async {
        _ = try? await decode(
            asset,
            frameIndex: frameIndex,
            maxPixelSize: maxPixelSize,
            priority: .utility
        )
    }

    func cachedPreview(_ asset: ImageAsset, frameIndex: Int = 0) -> DecodedImage? {
        cachedDecoded(
            asset,
            frameIndex: frameIndex,
            satisfying: ImageRenderPolicy.prefetchMaxPixelSize
        )
    }

    func cachedDecoded(
        _ asset: ImageAsset,
        frameIndex: Int,
        satisfying maxPixelSize: Int
    ) -> DecodedImage? {
        cachedDecode(satisfying: decodeKey(
            asset: asset,
            frameIndex: frameIndex,
            maxPixelSize: maxPixelSize
        ))
    }

    var indexedSourceFrameCount: Int {
        cachedTiers.count
    }
}

private extension ImagePipeline {
    private func invalidate(_ asset: ImageAsset) {
        let sourcePrefix = "\(asset.url.standardizedFileURL.path)|"
        let cachedSources = cachedTiers.keys.filter { $0.source.hasPrefix(sourcePrefix) }
        for sourceFrame in cachedSources {
            for tier in cachedTiers[sourceFrame] ?? [] {
                let key = DecodeKey(sourceFrame: sourceFrame, maxPixelSize: tier)
                cache.removeObject(forKey: key.cacheKey)
            }
            removeCacheIndex(for: sourceFrame)
        }
        let activeKeys = inFlight.keys.filter {
            $0.sourceFrame.source.hasPrefix(sourcePrefix)
        }
        for key in activeKeys {
            inFlight.removeValue(forKey: key)?.task.cancel()
        }
    }

    private func resolveDecode(
        url: URL,
        requestedKey: DecodeKey,
        consumerID: UUID,
        allowsDominatingFlight: Bool,
        priority: TaskPriority
    ) async throws -> DecodedImage {
        if let cached = cachedDecode(satisfying: requestedKey) { return cached }
        let acquired = acquireDecode(
            url: url,
            requestedKey: requestedKey,
            consumerID: consumerID,
            allowsDominatingFlight: allowsDominatingFlight,
            priority: priority
        )
        return try await withTaskCancellationHandler {
            let outcome: DecodeOutcome
            do {
                outcome = try await acquired.decode.task.value
                try Task.checkCancellation()
            } catch {
                return try await resolveDecodeFailure(
                    error,
                    acquired: acquired,
                    retry: DecodeRetry(
                        url: url,
                        requestedKey: requestedKey,
                        consumerID: consumerID,
                        priority: priority
                    )
                )
            }
            completeDecode(
                outcome,
                key: acquired.key,
                decodeID: acquired.decode.id,
                consumerID: consumerID
            )
            if acquired.key != requestedKey, !outcome.dominanceSafe {
                return try await resolveDecode(
                    url: url,
                    requestedKey: requestedKey,
                    consumerID: consumerID,
                    allowsDominatingFlight: false,
                    priority: priority
                )
            }
            return outcome.decoded
        } onCancel: {
            Task {
                await self.releaseConsumer(
                    key: acquired.key,
                    decodeID: acquired.decode.id,
                    consumerID: consumerID
                )
            }
        }
    }

    private func resolveDecodeFailure(
        _ error: Error,
        acquired: AcquiredDecode,
        retry: DecodeRetry
    ) async throws -> DecodedImage {
        let wasCancelled = Task.isCancelled || error is CancellationError
        if wasCancelled {
            releaseConsumer(
                key: acquired.key,
                decodeID: acquired.decode.id,
                consumerID: retry.consumerID
            )
        } else {
            failDecode(key: acquired.key, decodeID: acquired.decode.id)
        }
        guard !wasCancelled,
              acquired.key != retry.requestedKey
        else { throw error }

        // A failed larger decode proves nothing about the requested smaller budget.
        return try await resolveDecode(
            url: retry.url,
            requestedKey: retry.requestedKey,
            consumerID: retry.consumerID,
            allowsDominatingFlight: false,
            priority: retry.priority
        )
    }

    private func acquireDecode(
        url: URL,
        requestedKey: DecodeKey,
        consumerID: UUID,
        allowsDominatingFlight: Bool,
        priority: TaskPriority
    ) -> AcquiredDecode {
        if allowsDominatingFlight {
            let dominatingKey = inFlight.keys
                .filter {
                    $0.sourceFrame == requestedKey.sourceFrame
                        && $0.maxPixelSize >= requestedKey.maxPixelSize
                }
                .min { $0.maxPixelSize < $1.maxPixelSize }
            if let dominatingKey, var decode = inFlight[dominatingKey] {
                decode.consumers.insert(consumerID)
                inFlight[dominatingKey] = decode
                return AcquiredDecode(key: dominatingKey, decode: decode)
            }
        } else if var decode = inFlight[requestedKey] {
            decode.consumers.insert(consumerID)
            inFlight[requestedKey] = decode
            return AcquiredDecode(key: requestedKey, decode: decode)
        }

        let decode = InFlightDecode(
            id: UUID(),
            task: Task.detached(priority: priority) { [decoders] in
                var lastError: Error = ImageDecodingError.unsupported
                var dominanceSafe = true
                for decoder in decoders {
                    try Task.checkCancellation()
                    do {
                        let decoded = try await decoder.decode(ImageDecodeRequest(
                            url: url,
                            frameIndex: requestedKey.sourceFrame.frameIndex,
                            maxPixelSize: requestedKey.maxPixelSize,
                            priority: priority
                        ))
                        try Task.checkCancellation()
                        return DecodeOutcome(
                            decoded: decoded,
                            dominanceSafe: dominanceSafe
                        )
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        lastError = error
                        if error as? ImageDecodingError != .unsupported {
                            dominanceSafe = false
                        }
                    }
                }
                throw lastError
            },
            consumers: [consumerID]
        )
        inFlight[requestedKey] = decode
        return AcquiredDecode(key: requestedKey, decode: decode)
    }

    private func completeDecode(
        _ outcome: DecodeOutcome,
        key: DecodeKey,
        decodeID: UUID,
        consumerID: UUID
    ) {
        guard let decode = inFlight[key], decode.id == decodeID,
              decode.consumers.contains(consumerID)
        else { return }
        inFlight[key] = nil
        let decoded = outcome.decoded
        let cost = decoded.image.bytesPerRow * decoded.image.height
        // Растр крупнее половины лимита вымыл бы весь кэш ради одного объекта —
        // такой кадр показываем без кэширования.
        guard cost <= cache.totalCostLimit / 2 else { return }
        cache.setObject(DecodedImageBox(decoded), forKey: key.cacheKey, cost: cost)
        if outcome.dominanceSafe {
            if cachedTiers[key.sourceFrame] == nil {
                cacheIndexSequence &+= 1
                cacheIndexSequenceBySource[key.sourceFrame] = cacheIndexSequence
            }
            cachedTiers[key.sourceFrame, default: []].insert(key.maxPixelSize)
            pruneCacheIndexIfNeeded(for: key.sourceFrame)
        }
    }

    private func failDecode(key: DecodeKey, decodeID: UUID) {
        guard inFlight[key]?.id == decodeID else { return }
        inFlight[key] = nil
    }

    private func releaseConsumer(key: DecodeKey, decodeID: UUID, consumerID: UUID) {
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

    private func cachedDecode(satisfying requestedKey: DecodeKey) -> DecodedImage? {
        if let exact = cache.object(forKey: requestedKey.cacheKey)?.value {
            return exact
        }
        guard var tiers = cachedTiers[requestedKey.sourceFrame] else { return nil }
        for tier in tiers.filter({ $0 > requestedKey.maxPixelSize }).sorted() {
            let key = DecodeKey(sourceFrame: requestedKey.sourceFrame, maxPixelSize: tier)
            if let decoded = cache.object(forKey: key.cacheKey)?.value {
                return decoded
            }
            tiers.remove(tier)
        }
        if tiers.isEmpty {
            removeCacheIndex(for: requestedKey.sourceFrame)
        } else {
            cachedTiers[requestedKey.sourceFrame] = tiers
        }
        return nil
    }

    private func pruneCacheIndexIfNeeded(for sourceFrame: SourceFrameKey) {
        if var tiers = cachedTiers[sourceFrame], tiers.count > 16 {
            tiers = tiers.filter { tier in
                let key = DecodeKey(sourceFrame: sourceFrame, maxPixelSize: tier)
                return cache.object(forKey: key.cacheKey) != nil
            }
            if tiers.count > 16 {
                tiers = Set(tiers.sorted(by: >).prefix(16))
            }
            if tiers.isEmpty {
                removeCacheIndex(for: sourceFrame)
            } else {
                cachedTiers[sourceFrame] = tiers
            }
        }

        guard cachedTiers.count > Self.maximumIndexedSourceFrames else { return }
        let targetCount = cache.countLimit
        let removalCount = cachedTiers.count - targetCount
        let oldestSources = cacheIndexSequenceBySource
            .sorted { $0.value < $1.value }
            .prefix(removalCount)
            .map(\.key)
        for sourceFrame in oldestSources {
            removeCacheIndex(for: sourceFrame)
        }
    }

    private func removeCacheIndex(for sourceFrame: SourceFrameKey) {
        cachedTiers[sourceFrame] = nil
        cacheIndexSequenceBySource[sourceFrame] = nil
    }

    private func decodeKey(asset: ImageAsset, frameIndex: Int, maxPixelSize: Int) -> DecodeKey {
        DecodeKey(
            sourceFrame: SourceFrameKey(
                source: "\(asset.url.path)|\(FileContentFingerprint.make(for: asset.url))",
                frameIndex: frameIndex
            ),
            maxPixelSize: maxPixelSize
        )
    }
}

private final class DecodedImageBox: @unchecked Sendable {
    let value: DecodedImage
    init(_ value: DecodedImage) {
        self.value = value
    }
}
