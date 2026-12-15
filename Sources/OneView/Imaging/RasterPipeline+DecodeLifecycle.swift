import Foundation

extension RasterPipeline {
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

    func invalidate(_ asset: ImageAsset) async {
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

    func resolveDecode(
        _ retry: DecodeRetry,
        allowsDominatingFlight: Bool
    ) async throws -> RasterDecode {
        if let cached = await cachedDecode(satisfying: retry.requestedKey) { return cached }
        let acquired = acquireDecode(
            retry,
            allowsDominatingFlight: allowsDominatingFlight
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

    func resolveDecodeFailure(
        _ error: Error,
        acquired: AcquiredDecode,
        retry: DecodeRetry
    ) async throws -> RasterDecode {
        let callerCancelled = Task.isCancelled
        let wasCancelled = callerCancelled || error is CancellationError
        if callerCancelled {
            releaseConsumer(
                key: acquired.key,
                decodeID: acquired.decode.id,
                consumerID: retry.consumerID
            )
        } else {
            failDecode(key: acquired.key, decodeID: acquired.decode.id)
        }
        let retriesLowerPriorityFlight = !callerCancelled
            && error is CancellationError
            && retry.workToken == nil
            && retry.priority > acquired.decode.priority
        if retriesLowerPriorityFlight {
            return try await resolveDecode(
                retry,
                allowsDominatingFlight: false
            )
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

    func acquireDecode(
        _ retry: DecodeRetry,
        allowsDominatingFlight: Bool
    ) -> AcquiredDecode {
        let url = retry.url
        let requestedKey = retry.requestedKey
        let consumerID = retry.consumerID
        let priority = retry.priority
        let workToken = retry.workToken
        if allowsDominatingFlight {
            let dominatingKey = inFlight.keys
                .filter {
                    $0.sourceFrame == requestedKey.sourceFrame
                        && $0.maxPixelSize >= requestedKey.maxPixelSize
                }
                .min { $0.maxPixelSize < $1.maxPixelSize }
            if let dominatingKey, var decode = inFlight[dominatingKey] {
                decode.consumers[consumerID] = workToken
                inFlight[dominatingKey] = decode
                return AcquiredDecode(key: dominatingKey, decode: decode)
            }
        } else if var decode = inFlight[requestedKey] {
            decode.consumers[consumerID] = workToken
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
            priority: priority,
            consumers: [consumerID: workToken]
        )
        inFlight[requestedKey] = decode
        return AcquiredDecode(key: requestedKey, decode: decode)
    }

    func completeDecode(
        _ decoded: RasterDecode,
        key: DecodeKey,
        decodeID: UUID,
        consumerID: UUID,
        workToken: PresentationMemoryBudget.WorkToken?
    ) async {
        guard let decode = inFlight[key], decode.id == decodeID,
              decode.consumers.keys.contains(consumerID)
        else { return }
        inFlight[key] = nil
        let effectiveWorkToken: PresentationMemoryBudget.WorkToken? =
            decode.consumers.values.contains(nil) ? nil : workToken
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
            workToken: effectiveWorkToken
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

    func failDecode(key: DecodeKey, decodeID: UUID) {
        guard inFlight[key]?.id == decodeID else { return }
        inFlight[key] = nil
    }

    func releaseConsumer(key: DecodeKey, decodeID: UUID, consumerID: UUID) {
        guard var decode = inFlight[key], decode.id == decodeID,
              decode.consumers.removeValue(forKey: consumerID) != nil
        else { return }
        if decode.consumers.isEmpty {
            inFlight[key] = nil
            decode.task.cancel()
        } else {
            inFlight[key] = decode
        }
    }
}
