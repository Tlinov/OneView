import Foundation

package actor RasterPipeline {
    private struct SourceFrameKey: Hashable {
        let sourcePath: String
        let sourceFingerprint: String
        let frameIndex: Int

        var cacheKeyPrefix: String {
            "\(sourcePath)|\(sourceFingerprint)|\(frameIndex)"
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
        let workToken: PresentationMemoryBudget.WorkToken?
        let remainingSourceChangeRetries: Int
    }

    private struct InFlightDecode {
        let id: UUID
        let task: Task<RasterDecode, Error>
        let pendingResult: RasterDecodePendingResult
        var consumers: Set<UUID>
    }

    private struct CachedDecode {
        let admissionID: UUID
        let artifactID: PresentationMemoryBudget.ArtifactID
        let value: RasterDecode
    }

    private let decoder: any RasterDecoder
    private let resourceBudget: PresentationMemoryBudget
    private let cacheRetention: PresentationMemoryBudget.ArtifactRetention
    private let resourceOwnerID = UUID()
    private var cache: [DecodeKey: CachedDecode] = [:]
    private var cachedTiers: [SourceFrameKey: Set<Int>] = [:]
    private var inFlight: [DecodeKey: InFlightDecode] = [:]

    package init() {
        decoder = ImageIORasterDecoder(memoryBudget: .shared)
        resourceBudget = .shared
        cacheRetention = .neighbor
    }

    package init(decoder: any RasterDecoder) {
        self.decoder = decoder
        resourceBudget = .shared
        cacheRetention = .neighbor
    }

    init(
        decoder: (any RasterDecoder)? = nil,
        resourceBudget: PresentationMemoryBudget = .shared,
        cacheRetention: PresentationMemoryBudget.ArtifactRetention = .neighbor
    ) {
        self.decoder = decoder ?? ImageIORasterDecoder(memoryBudget: resourceBudget)
        self.resourceBudget = resourceBudget
        self.cacheRetention = cacheRetention
    }

    deinit {
        let resourceBudget = resourceBudget
        let resourceOwnerID = resourceOwnerID
        Task { await resourceBudget.retireOwner(resourceOwnerID) }
    }

    package func decode(
        _ asset: ImageAsset,
        frameIndex: Int,
        maxPixelSize: Int,
        priority: TaskPriority? = nil
    ) async throws -> RasterDecode {
        let key = decodeKey(asset: asset, frameIndex: frameIndex, maxPixelSize: maxPixelSize)
        if let cached = await cachedDecode(satisfying: key) { return cached }

        return try await resolveDecode(
            DecodeRetry(
                url: asset.url,
                requestedKey: key,
                consumerID: UUID(),
                priority: priority ?? Task.currentPriority,
                workToken: nil,
                remainingSourceChangeRetries: 1
            ),
            allowsDominatingFlight: true
        )
    }

    package func reload(
        _ asset: ImageAsset,
        frameIndex: Int,
        maxPixelSize: Int,
        priority: TaskPriority? = nil
    ) async throws -> RasterDecode {
        await invalidate(asset)
        let key = decodeKey(asset: asset, frameIndex: frameIndex, maxPixelSize: maxPixelSize)
        return try await resolveDecode(
            DecodeRetry(
                url: asset.url,
                requestedKey: key,
                consumerID: UUID(),
                priority: priority ?? Task.currentPriority,
                workToken: nil,
                remainingSourceChangeRetries: 1
            ),
            allowsDominatingFlight: false
        )
    }

    @discardableResult
    func prefetch(
        _ asset: ImageAsset,
        frameIndex: Int = 0,
        maxPixelSize: Int = ImageRenderPolicy.prefetchMaxPixelSize,
        workToken: PresentationMemoryBudget.WorkToken? = nil
    ) async -> PresentationPrefetchOutcome {
        if let workToken {
            return await prefetchWithinManagedWork(
                asset,
                frameIndex: frameIndex,
                maxPixelSize: maxPixelSize,
                workToken: workToken
            )
        }
        do {
            return try await resourceBudget.withManagedWork(priority: .prefetch) { token in
                await self.prefetchWithinManagedWork(
                    asset,
                    frameIndex: frameIndex,
                    maxPixelSize: maxPixelSize,
                    workToken: token
                )
            }
        } catch is CancellationError {
            return .cancelled
        } catch {
            return Task.isCancelled ? .cancelled : .failed
        }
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
}

private extension RasterPipeline {
    func prefetchWithinManagedWork(
        _ asset: ImageAsset,
        frameIndex: Int,
        maxPixelSize: Int,
        workToken: PresentationMemoryBudget.WorkToken
    ) async -> PresentationPrefetchOutcome {
        let key = decodeKey(asset: asset, frameIndex: frameIndex, maxPixelSize: maxPixelSize)
        do {
            _ = try await resolveDecode(
                DecodeRetry(
                    url: asset.url,
                    requestedKey: key,
                    consumerID: UUID(),
                    priority: .utility,
                    workToken: workToken,
                    remainingSourceChangeRetries: 1
                ),
                allowsDominatingFlight: true
            )
            try Task.checkCancellation()
            return await cachedDecode(satisfying: key) == nil ? .failed : .admitted
        } catch is CancellationError {
            return .cancelled
        } catch {
            return Task.isCancelled ? .cancelled : .failed
        }
    }

    private func invalidate(_ asset: ImageAsset) async {
        let sourcePath = asset.url.standardizedFileURL.path
        let cachedSources = cachedTiers.keys.filter { $0.sourcePath == sourcePath }
        for sourceFrame in cachedSources {
            for tier in cachedTiers[sourceFrame] ?? [] {
                let key = DecodeKey(sourceFrame: sourceFrame, maxPixelSize: tier)
                if let cached = cache.removeValue(forKey: key) {
                    await resourceBudget.removeArtifact(cached.artifactID)
                }
            }
            removeCacheIndex(for: sourceFrame)
        }
        let activeKeys = inFlight.keys.filter {
            $0.sourceFrame.sourcePath == sourcePath
        }
        for key in activeKeys {
            inFlight.removeValue(forKey: key)?.task.cancel()
        }
    }

    private func resolveDecode(
        _ retry: DecodeRetry,
        allowsDominatingFlight: Bool
    ) async throws -> RasterDecode {
        if let cached = await cachedDecode(satisfying: retry.requestedKey) { return cached }
        let acquired = acquireDecode(
            url: retry.url,
            requestedKey: retry.requestedKey,
            consumerID: retry.consumerID,
            allowsDominatingFlight: allowsDominatingFlight,
            priority: retry.priority
        )
        return try await withTaskCancellationHandler {
            let decoded: RasterDecode
            do {
                decoded = try await acquired.decode.pendingResult.value(for: retry.consumerID)
                try Task.checkCancellation()
            } catch {
                return try await resolveDecodeFailure(
                    error,
                    acquired: acquired,
                    retry: retry
                )
            }
            await completeDecode(
                decoded,
                key: acquired.key,
                decodeID: acquired.decode.id,
                consumerID: retry.consumerID,
                workToken: retry.workToken
            )
            return decoded
        } onCancel: {
            Task {
                await self.releaseConsumer(
                    key: acquired.key,
                    decodeID: acquired.decode.id,
                    consumerID: retry.consumerID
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
        let isSourceChange = error as? PresentationPreparationError
            == .sourceChangedDuringPreparation
        if !wasCancelled, isSourceChange, retry.remainingSourceChangeRetries > 0 {
            let refreshedKey = decodeKey(
                url: retry.url,
                frameIndex: retry.requestedKey.sourceFrame.frameIndex,
                maxPixelSize: retry.requestedKey.maxPixelSize
            )
            guard refreshedKey != retry.requestedKey else { throw error }
            return try await resolveDecode(
                DecodeRetry(
                    url: retry.url,
                    requestedKey: refreshedKey,
                    consumerID: retry.consumerID,
                    priority: retry.priority,
                    workToken: retry.workToken,
                    remainingSourceChangeRetries: retry.remainingSourceChangeRetries - 1
                ),
                allowsDominatingFlight: true
            )
        }
        guard !wasCancelled,
              acquired.key != retry.requestedKey
        else { throw error }

        // A failed larger decode proves nothing about the requested smaller budget.
        return try await resolveDecode(
            retry,
            allowsDominatingFlight: false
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

        let pendingResult = RasterDecodePendingResult()
        let task = Task.detached(priority: priority) { [decoder] in
            do {
                try Task.checkCancellation()
                let decoded = try await decoder.decode(RasterDecodeRequest(
                    url: url,
                    frameIndex: requestedKey.sourceFrame.frameIndex,
                    maxPixelSize: requestedKey.maxPixelSize,
                    priority: priority,
                    expectedFingerprint: requestedKey.sourceFrame.sourceFingerprint
                ))
                guard FileContentFingerprint.make(for: url)
                    == requestedKey.sourceFrame.sourceFingerprint
                else {
                    throw PresentationPreparationError.sourceChangedDuringPreparation
                }
                try Task.checkCancellation()
                await pendingResult.resolve(.success(decoded))
                return decoded
            } catch {
                await pendingResult.resolve(.failure(error))
                throw error
            }
        }
        let decode = InFlightDecode(
            id: UUID(),
            task: task,
            pendingResult: pendingResult,
            consumers: [consumerID]
        )
        inFlight[requestedKey] = decode
        return AcquiredDecode(key: requestedKey, decode: decode)
    }

    private func completeDecode(
        _ decoded: RasterDecode,
        key: DecodeKey,
        decodeID: UUID,
        consumerID: UUID,
        workToken: PresentationMemoryBudget.WorkToken?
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
        let admitted = await resourceBudget.admitArtifact(
            artifactID,
            cost: cost,
            retention: cacheRetention,
            workToken: workToken
        ) { [weak self, admissionID] in
            await self?.evictFromBudget(key, admissionID: admissionID)
        }
        guard admitted, cache[key]?.admissionID == admissionID else {
            if cache[key]?.admissionID == admissionID {
                cache[key] = nil
            }
            return
        }
        cachedTiers[key.sourceFrame, default: []].insert(key.maxPixelSize)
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

    private func removeCacheIndex(for sourceFrame: SourceFrameKey) {
        cachedTiers[sourceFrame] = nil
    }

    private func decodeKey(asset: ImageAsset, frameIndex: Int, maxPixelSize: Int) -> DecodeKey {
        decodeKey(url: asset.url, frameIndex: frameIndex, maxPixelSize: maxPixelSize)
    }

    private func decodeKey(url: URL, frameIndex: Int, maxPixelSize: Int) -> DecodeKey {
        let url = url.standardizedFileURL
        return DecodeKey(
            sourceFrame: SourceFrameKey(
                sourcePath: url.path,
                sourceFingerprint: FileContentFingerprint.make(for: url),
                frameIndex: frameIndex
            ),
            maxPixelSize: maxPixelSize
        )
    }

    private func artifactID(
        for key: DecodeKey,
        admissionID: UUID
    ) -> PresentationMemoryBudget.ArtifactID {
        PresentationMemoryBudget.ArtifactID(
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

private actor RasterDecodePendingResult {
    private enum State {
        case pending([UUID: CheckedContinuation<RasterDecode, Error>])
        case resolved(Result<RasterDecode, Error>)
    }

    private var state: State = .pending([:])

    func value(for consumerID: UUID) async throws -> RasterDecode {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                switch state {
                case var .pending(waiters):
                    waiters[consumerID] = continuation
                    state = .pending(waiters)
                case let .resolved(result):
                    continuation.resume(with: result)
                }
            }
        } onCancel: {
            Task { await self.cancel(consumerID) }
        }
    }

    func resolve(_ result: Result<RasterDecode, Error>) {
        guard case let .pending(waiters) = state else { return }
        state = .resolved(result)
        for continuation in waiters.values {
            continuation.resume(with: result)
        }
    }

    private func cancel(_ consumerID: UUID) {
        guard case var .pending(waiters) = state,
              let continuation = waiters.removeValue(forKey: consumerID)
        else { return }
        state = .pending(waiters)
        continuation.resume(throwing: CancellationError())
    }
}
