import Foundation

private struct PreviewRequestKey: Hashable {
    let source: String
    let maximumPixelDimension: Int

    var artifactKey: String {
        "\(source)|\(maximumPixelDimension)"
    }
}

private struct CachedPreviewFrame {
    let admissionID: UUID
    let artifactID: PresentationMemoryBudget.ArtifactID
    let frame: OneViewPreviewFrame
}

private struct SharedPreviewFlight {
    let id: UUID
    let task: Task<Void, Never>
    let pendingResult: SharedPreviewPendingResult
    var consumers: Set<UUID>
}

private struct PreviewLease {
    let key: PreviewRequestKey
    let flightID: UUID
    let consumerID: UUID
    let pendingResult: SharedPreviewPendingResult
}

/// The process-wide passive embedding boundary. It owns only bounded still
/// frames and shared preparation flights; interactive native engines belong to
/// their presentation sessions.
public actor OneViewPreviewService {
    public static let shared = OneViewPreviewService()

    private let renderer: OneViewPassivePreviewPipeline
    private let memoryBudget: PresentationMemoryBudget
    private let resourceOwnerID = UUID()
    private var cache: [PreviewRequestKey: CachedPreviewFrame] = [:]
    private var flights: [PreviewRequestKey: SharedPreviewFlight] = [:]

    public init() {
        let memoryBudget = PresentationMemoryBudget.shared
        renderer = OneViewPassivePreviewPipeline(
            rasterPipeline: RasterPipeline(
                resourceBudget: memoryBudget,
                cacheRetention: .passive
            ),
            memoryBudget: memoryBudget
        )
        self.memoryBudget = memoryBudget
    }

    init(
        pipeline: RasterPipeline,
        resourceBudget: PresentationMemoryBudget = .shared
    ) {
        renderer = OneViewPassivePreviewPipeline(
            rasterPipeline: pipeline,
            memoryBudget: resourceBudget
        )
        memoryBudget = resourceBudget
    }

    init(
        renderer: OneViewPassivePreviewPipeline,
        memoryBudget: PresentationMemoryBudget
    ) {
        self.renderer = renderer
        self.memoryBudget = memoryBudget
    }

    deinit {
        let memoryBudget = memoryBudget
        let resourceOwnerID = resourceOwnerID
        Task { await memoryBudget.retireOwner(resourceOwnerID) }
    }

    public func preview(
        for fileURL: URL,
        maximumPixelDimension: Int = 1024
    ) async throws -> OneViewPreviewFrame {
        var request = normalizedRequest(
            fileURL: fileURL,
            maximumPixelDimension: maximumPixelDimension
        )
        request.pressureEpoch = await memoryBudget.pressureEpoch
        let key = requestKey(for: request)
        if let cached = cache[key] {
            await memoryBudget.touch(cached.artifactID)
            return cached.frame
        }
        return try await value(for: acquireFlight(key: key, request: request))
    }
}

private extension OneViewPreviewService {
    func normalizedRequest(
        fileURL: URL,
        maximumPixelDimension: Int
    ) -> OneViewPassivePreviewRequest {
        OneViewPassivePreviewRequest(
            fileURL: fileURL.standardizedFileURL,
            maximumPixelDimension: min(max(maximumPixelDimension, 64), 4096),
            priority: Task.currentPriority
        )
    }

    func requestKey(for request: OneViewPassivePreviewRequest) -> PreviewRequestKey {
        PreviewRequestKey(
            source: "\(request.fileURL.path)|\(FileContentFingerprint.make(for: request.fileURL))",
            maximumPixelDimension: request.maximumPixelDimension
        )
    }

    func acquireFlight(
        key: PreviewRequestKey,
        request: OneViewPassivePreviewRequest
    ) -> PreviewLease {
        let consumerID = UUID()
        if var flight = flights[key] {
            flight.consumers.insert(consumerID)
            flights[key] = flight
            return lease(key: key, flight: flight, consumerID: consumerID)
        }

        let renderer = renderer
        let flightID = UUID()
        let pendingResult = SharedPreviewPendingResult()
        let flight = SharedPreviewFlight(
            id: flightID,
            task: Task(priority: request.priority) {
                let result: Result<OneViewPassivePreviewResult, Error>
                do {
                    let rendered = try await renderer.render(request)
                    result = .success(rendered)
                } catch {
                    result = .failure(error)
                }
                await self.completeFlight(
                    result,
                    pressureEpoch: request.pressureEpoch,
                    key: key,
                    flightID: flightID,
                    pendingResult: pendingResult
                )
            },
            pendingResult: pendingResult,
            consumers: [consumerID]
        )
        flights[key] = flight
        return lease(key: key, flight: flight, consumerID: consumerID)
    }

    func lease(
        key: PreviewRequestKey,
        flight: SharedPreviewFlight,
        consumerID: UUID
    ) -> PreviewLease {
        PreviewLease(
            key: key,
            flightID: flight.id,
            consumerID: consumerID,
            pendingResult: flight.pendingResult
        )
    }

    func value(for lease: PreviewLease) async throws -> OneViewPreviewFrame {
        try await withTaskCancellationHandler {
            let result = try await lease.pendingResult.value(
                waiterID: lease.consumerID
            )
            try Task.checkCancellation()
            return result.frame
        } onCancel: {
            Task { await self.releaseConsumer(lease) }
        }
    }

    func completeFlight(
        _ result: Result<OneViewPassivePreviewResult, Error>,
        pressureEpoch: UInt64?,
        key: PreviewRequestKey,
        flightID: UUID,
        pendingResult: SharedPreviewPendingResult
    ) async {
        guard let flight = flights[key],
              flight.id == flightID,
              flight.pendingResult === pendingResult
        else {
            await pendingResult.resolve(.failure(CancellationError()))
            return
        }
        flights[key] = nil
        if case let .success(rendered) = result, rendered.needsFrameCache {
            await cache(rendered.frame, for: key, pressureEpoch: pressureEpoch)
        }
        await pendingResult.resolve(result)
    }

    func releaseConsumer(_ lease: PreviewLease) {
        guard var flight = flights[lease.key],
              flight.id == lease.flightID,
              flight.consumers.remove(lease.consumerID) != nil
        else { return }
        if flight.consumers.isEmpty {
            flights[lease.key] = nil
            flight.task.cancel()
        } else {
            flights[lease.key] = flight
        }
    }

    func cache(_ frame: OneViewPreviewFrame, for key: PreviewRequestKey, pressureEpoch: UInt64?) async {
        let admissionID = UUID()
        let artifactID = PresentationMemoryBudget.ArtifactID(
            owner: resourceOwnerID,
            key: "\(key.artifactKey)|\(admissionID.uuidString)"
        )
        cache[key] = CachedPreviewFrame(
            admissionID: admissionID,
            artifactID: artifactID,
            frame: frame
        )
        let admitted = await memoryBudget.admitArtifact(
            artifactID,
            cost: frame.image.bytesPerRow * frame.image.height,
            retention: .passive,
            pressureEpoch: pressureEpoch
        ) { [weak self, admissionID] in
            await self?.evict(key, admissionID: admissionID)
        }
        guard !admitted, cache[key]?.admissionID == admissionID else { return }
        cache[key] = nil
    }

    func evict(_ key: PreviewRequestKey, admissionID: UUID) {
        guard cache[key]?.admissionID == admissionID else { return }
        cache[key] = nil
    }
}

private actor SharedPreviewPendingResult {
    private var result: Result<OneViewPassivePreviewResult, Error>?
    private var waiters: [UUID: CheckedContinuation<OneViewPassivePreviewResult, Error>] = [:]

    func value(waiterID: UUID) async throws -> OneViewPassivePreviewResult {
        try Task.checkCancellation()
        if let result { return try result.get() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if let result {
                    continuation.resume(with: result)
                } else {
                    waiters[waiterID] = continuation
                }
            }
        } onCancel: {
            Task { await self.cancel(waiterID: waiterID) }
        }
    }

    func resolve(_ result: Result<OneViewPassivePreviewResult, Error>) {
        guard self.result == nil else { return }
        self.result = result
        let continuations = waiters.values
        waiters.removeAll(keepingCapacity: false)
        continuations.forEach { $0.resume(with: result) }
    }

    private func cancel(waiterID: UUID) {
        waiters.removeValue(forKey: waiterID)?.resume(throwing: CancellationError())
    }
}
