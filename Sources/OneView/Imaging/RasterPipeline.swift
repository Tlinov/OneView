import Foundation

package actor RasterPipeline {
    struct SourceFrameKey: Hashable {
        let sourcePath: String
        let sourceFingerprint: String
        let frameIndex: Int

        var cacheKeyPrefix: String {
            "\(sourcePath)|\(sourceFingerprint)|\(frameIndex)"
        }
    }

    struct DecodeKey: Hashable {
        let sourceFrame: SourceFrameKey
        let maxPixelSize: Int

        var artifactKey: String {
            "\(sourceFrame.cacheKeyPrefix)|\(maxPixelSize)"
        }
    }

    struct AcquiredDecode {
        let key: DecodeKey
        let decode: InFlightDecode
    }

    struct DecodeRetry {
        let url: URL
        let requestedKey: DecodeKey
        let consumerID: UUID
        let priority: TaskPriority
        let workToken: PresentationMemoryBudget.WorkToken?
        let remainingSourceChangeRetries: Int
    }

    struct InFlightDecode {
        let id: UUID
        let task: Task<RasterDecode, Error>
        let pendingResult: RasterDecodePendingResult
        let priority: TaskPriority
        var consumers: [UUID: PresentationMemoryBudget.WorkToken?]
    }

    struct CachedDecode {
        let admissionID: UUID
        let artifactID: PresentationMemoryBudget.ArtifactID
        let value: RasterDecode
    }

    let decoder: any RasterDecoder
    let resourceBudget: PresentationMemoryBudget
    let cacheRetention: PresentationMemoryBudget.ArtifactRetention
    let resourceOwnerID = UUID()
    var cache: [DecodeKey: CachedDecode] = [:]
    var cachedTiers: [SourceFrameKey: Set<Int>] = [:]
    var inFlight: [DecodeKey: InFlightDecode] = [:]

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
