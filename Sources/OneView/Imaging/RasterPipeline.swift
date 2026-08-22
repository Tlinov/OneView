import Foundation

actor RasterPipeline {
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

        var artifactKey: String {
            "\(sourceFrame.cacheKeyPrefix)|\(maxPixelSize)"
        }
    }

    private struct AcquiredDecode {
        let key: DecodeKey
        let decode: InFlightDecode
    }

    private struct DecodeRetry {
        let url: URL
        let requestedKey: DecodeKey
        let consumerID: UUID
        let priority: TaskPriority
    }

    private struct InFlightDecode {
        let id: UUID
        let task: Task<RasterDecode, Error>
        var consumers: Set<UUID>
    }

    private struct CachedDecode {
        let admissionID: UUID
        let artifactID: PresentationResourceBudget.ArtifactID
        let value: RasterDecode
    }

    private let decoder: any RasterDecoder
    private let resourceBudget: PresentationResourceBudget
    private let cacheRetention: PresentationResourceBudget.Retention
    private let resourceOwnerID = UUID()
    private var cache: [DecodeKey: CachedDecode] = [:]
    private var cachedTiers: [SourceFrameKey: Set<Int>] = [:]
    private var cacheIndexSequenceBySource: [SourceFrameKey: UInt64] = [:]
    private var cacheIndexSequence: UInt64 = 0
    private var inFlight: [DecodeKey: InFlightDecode] = [:]

    init(
        decoder: any RasterDecoder = ImageIORasterDecoder(),
        resourceBudget: PresentationResourceBudget = .shared,
        cacheRetention: PresentationResourceBudget.Retention = .neighbor
    ) {
        self.decoder = decoder
        self.resourceBudget = resourceBudget
        self.cacheRetention = cacheRetention
    }

    deinit {
        let resourceBudget = resourceBudget
        let resourceOwnerID = resourceOwnerID
        Task { await resourceBudget.retireOwner(resourceOwnerID) }
    }

    func decode(
        _ asset: ImageAsset,
        frameIndex: Int,
        maxPixelSize: Int,
        priority: TaskPriority? = nil
    ) async throws -> RasterDecode {
        let key = decodeKey(asset: asset, frameIndex: frameIndex, maxPixelSize: maxPixelSize)
        if let cached = await cachedDecode(satisfying: key) { return cached }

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
    ) async throws -> RasterDecode {
        await invalidate(asset)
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

    func cachedPreview(_ asset: ImageAsset, frameIndex: Int = 0) async -> RasterDecode? {
        await cachedDecoded(
            asset,
            frameIndex: frameIndex,
            satisfying: ImageRenderPolicy.prefetchMaxPixelSize
        )
    }

    func cachedDecoded(
        _ asset: ImageAsset,
        frameIndex: Int,
        satisfying maxPixelSize: Int
    ) async -> RasterDecode? {
        await cachedDecode(satisfying: decodeKey(
            asset: asset,
            frameIndex: frameIndex,
            maxPixelSize: maxPixelSize
        ))
    }

    var indexedSourceFrameCount: Int {
        cachedTiers.count
    }
}

private extension RasterPipeline {
    private func invalidate(_ asset: ImageAsset) async {
        let sourcePrefix = "\(asset.url.standardizedFileURL.path)|"
        let cachedSources = cachedTiers.keys.filter { $0.source.hasPrefix(sourcePrefix) }
        for sourceFrame in cachedSources {
            for tier in cachedTiers[sourceFrame] ?? [] {
                let key = DecodeKey(sourceFrame: sourceFrame, maxPixelSize: tier)
                if let cached = cache.removeValue(forKey: key) {
                    await resourceBudget.remove(cached.artifactID)
                }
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
    ) async throws -> RasterDecode {
        if let cached = await cachedDecode(satisfying: requestedKey) { return cached }
        let acquired = acquireDecode(
            url: url,
            requestedKey: requestedKey,
            consumerID: consumerID,
            allowsDominatingFlight: allowsDominatingFlight,
            priority: priority
        )
        return try await withTaskCancellationHandler {
            let decoded: RasterDecode
            do {
                decoded = try await acquired.decode.task.value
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
            await completeDecode(
                decoded,
                key: acquired.key,
                decodeID: acquired.decode.id,
                consumerID: consumerID
            )
            return decoded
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
    ) async throws -> RasterDecode {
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
            task: Task.detached(priority: priority) { [decoder] in
                try Task.checkCancellation()
                let decoded = try await decoder.decode(RasterDecodeRequest(
                    url: url,
                    frameIndex: requestedKey.sourceFrame.frameIndex,
                    maxPixelSize: requestedKey.maxPixelSize,
                    priority: priority
                ))
                try Task.checkCancellation()
                return decoded
            },
            consumers: [consumerID]
        )
        inFlight[requestedKey] = decode
        return AcquiredDecode(key: requestedKey, decode: decode)
    }

    private func completeDecode(
        _ decoded: RasterDecode,
        key: DecodeKey,
        decodeID: UUID,
        consumerID: UUID
    ) async {
        guard let decode = inFlight[key], decode.id == decodeID,
              decode.consumers.contains(consumerID)
        else { return }
        inFlight[key] = nil
        let cost = decoded.image.bytesPerRow * decoded.image.height
        let admissionID = UUID()
        let artifactID = artifactID(for: key, admissionID: admissionID)
        cache[key] = CachedDecode(
            admissionID: admissionID,
            artifactID: artifactID,
            value: decoded
        )
        let admitted = await resourceBudget.admit(
            artifactID,
            cost: cost,
            retention: cacheRetention
        ) { [weak self, admissionID] in
            await self?.evictFromBudget(key, admissionID: admissionID)
        }
        guard admitted, cache[key]?.admissionID == admissionID else {
            if cache[key]?.admissionID == admissionID {
                cache[key] = nil
            }
            return
        }
        if cachedTiers[key.sourceFrame] == nil {
            cacheIndexSequence &+= 1
            cacheIndexSequenceBySource[key.sourceFrame] = cacheIndexSequence
        }
        cachedTiers[key.sourceFrame, default: []].insert(key.maxPixelSize)
        await pruneCacheIndexIfNeeded(for: key.sourceFrame)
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

    private func cachedDecode(satisfying requestedKey: DecodeKey) async -> RasterDecode? {
        if let exact = cache[requestedKey] {
            await resourceBudget.touch(exact.artifactID)
            return exact.value
        }
        guard var tiers = cachedTiers[requestedKey.sourceFrame] else { return nil }
        for tier in tiers.filter({ $0 > requestedKey.maxPixelSize }).sorted() {
            let key = DecodeKey(sourceFrame: requestedKey.sourceFrame, maxPixelSize: tier)
            if let decoded = cache[key] {
                await resourceBudget.touch(decoded.artifactID)
                return decoded.value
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

    private func pruneCacheIndexIfNeeded(for sourceFrame: SourceFrameKey) async {
        if var tiers = cachedTiers[sourceFrame], tiers.count > 16 {
            tiers = tiers.filter { tier in cache[DecodeKey(
                sourceFrame: sourceFrame,
                maxPixelSize: tier
            )] != nil }
            if tiers.count > 16 {
                let retained = Set(tiers.sorted(by: >).prefix(16))
                for tier in tiers.subtracting(retained) {
                    let key = DecodeKey(sourceFrame: sourceFrame, maxPixelSize: tier)
                    if let cached = cache.removeValue(forKey: key) {
                        await resourceBudget.remove(cached.artifactID)
                    }
                }
                tiers = retained
            }
            if tiers.isEmpty {
                removeCacheIndex(for: sourceFrame)
            } else {
                cachedTiers[sourceFrame] = tiers
            }
        }

        guard cachedTiers.count > Self.maximumIndexedSourceFrames else { return }
        let targetCount = 64
        let removalCount = cachedTiers.count - targetCount
        let oldestSources = cacheIndexSequenceBySource
            .sorted { $0.value < $1.value }
            .prefix(removalCount)
            .map(\.key)
        for sourceFrame in oldestSources {
            for tier in cachedTiers[sourceFrame] ?? [] {
                let key = DecodeKey(sourceFrame: sourceFrame, maxPixelSize: tier)
                if let cached = cache.removeValue(forKey: key) {
                    await resourceBudget.remove(cached.artifactID)
                }
            }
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

    private func artifactID(
        for key: DecodeKey,
        admissionID: UUID
    ) -> PresentationResourceBudget.ArtifactID {
        PresentationResourceBudget.ArtifactID(
            owner: resourceOwnerID,
            key: "\(key.artifactKey)|\(admissionID.uuidString)"
        )
    }

    private func evictFromBudget(_ key: DecodeKey, admissionID: UUID) {
        guard cache[key]?.admissionID == admissionID else { return }
        cache[key] = nil
        guard var tiers = cachedTiers[key.sourceFrame] else { return }
        tiers.remove(key.maxPixelSize)
        if tiers.isEmpty {
            removeCacheIndex(for: key.sourceFrame)
        } else {
            cachedTiers[key.sourceFrame] = tiers
        }
    }
}
