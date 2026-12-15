import Foundation

@MainActor
package final class NeighborPrefetchController {
    typealias ResolvePlan = @Sendable (ImageAsset) async throws -> PresentationPlan
    typealias PrefetchAsset = @Sendable (
        _ asset: ImageAsset,
        _ plan: PresentationPlan,
        _ workToken: PresentationMemoryBudget.WorkToken
    ) async -> PresentationPrefetchOutcome
    typealias ReconcileVideoNeighborTargets = @Sendable (
        VideoNeighborTargetLease
    ) async -> Void

    private enum FlightPhase: Equatable {
        case resolving
        case prefetching
    }

    private struct Flight {
        let id: UUID
        let task: Task<Void, Never>
        let sourceFingerprint: String
        var phase: FlightPhase
    }

    private let memoryBudget: PresentationMemoryBudget
    private let videoLeaseOwnerID = UUID()
    private let reconcileVideoNeighborTargets: ReconcileVideoNeighborTargets
    private let resolvePlan: ResolvePlan
    private let prefetchAsset: PrefetchAsset
    private var flights: [URL: Flight] = [:]
    private var admittedFingerprints: [URL: String] = [:]
    private var videoLeaseRevision: UInt64 = 0
    private var targetReconciliationTask: Task<Void, Never>?

    init(
        memoryBudget: PresentationMemoryBudget = .shared,
        reconcileVideoNeighborTargets: @escaping ReconcileVideoNeighborTargets = { _ in },
        resolvePlan: @escaping ResolvePlan,
        prefetchAsset: @escaping PrefetchAsset
    ) {
        self.memoryBudget = memoryBudget
        self.reconcileVideoNeighborTargets = reconcileVideoNeighborTargets
        self.resolvePlan = resolvePlan
        self.prefetchAsset = prefetchAsset
    }

    package convenience init(
        pipeline: RasterPipeline,
        presentationResolver: PresentationResolver,
        sourceRepository: PresentationSourceRepository
    ) {
        self.init(
            reconcileVideoNeighborTargets: { lease in
                await sourceRepository.reconcileVideoNeighborTargets(lease)
            },
            resolvePlan: { asset in
                try await presentationResolver.resolve(asset.url)
            },
            prefetchAsset: { asset, plan, workToken in
                switch plan {
                case .raster:
                    await pipeline.prefetch(asset, workToken: workToken)
                case .pdf, .svg, .video, .text, .systemPreview:
                    await sourceRepository.prefetch(asset, plan: plan, workToken: workToken)
                }
            }
        )
    }

    deinit {
        targetReconciliationTask?.cancel()
        for flight in flights.values {
            flight.task.cancel()
        }
        let lease = VideoNeighborTargetLease(
            ownerID: videoLeaseOwnerID,
            revision: videoLeaseRevision &+ 1,
            targets: [],
            retiresOwner: true
        )
        let reconcileVideoNeighborTargets = reconcileVideoNeighborTargets
        Task {
            await reconcileVideoNeighborTargets(lease)
        }
    }

    package func prefetch(catalog: [ImageAsset], selectedIndex: Int?) {
        var neighbors: [ImageAsset] = []
        neighbors.reserveCapacity(2)
        var selectedID: URL?
        if let index = selectedIndex, catalog.indices.contains(index) {
            selectedID = catalog[index].id
            if index > catalog.startIndex { neighbors.append(catalog[index - 1]) }
            if index + 1 < catalog.endIndex { neighbors.append(catalog[index + 1]) }
        }

        let targets = Set(neighbors.map(\.id))
        for (id, flight) in flights where !targets.contains(id) {
            if id == selectedID, flight.phase == .prefetching { continue }
            flight.task.cancel()
            flights[id] = nil
        }
        for id in admittedFingerprints.keys where !targets.contains(id) {
            admittedFingerprints[id] = nil
        }

        videoLeaseRevision &+= 1
        let lease = VideoNeighborTargetLease(
            ownerID: videoLeaseOwnerID, revision: videoLeaseRevision, targets: targets
        )
        targetReconciliationTask?.cancel()
        targetReconciliationTask = Task(priority: .utility) { [weak self, reconcileVideoNeighborTargets] in
            await reconcileVideoNeighborTargets(lease)
            for asset in neighbors {
                guard !Task.isCancelled else { return }
                let fingerprint = await Self.fingerprint(for: asset.url)
                guard !Task.isCancelled, self?.videoLeaseRevision == lease.revision else { return }
                self?.requestPrefetch(asset, fingerprint: fingerprint)
            }
        }
    }

    @concurrent
    private static func fingerprint(for url: URL) async -> String {
        FileContentFingerprint.make(for: url)
    }

    /// Stop pending resolution before the visible load. A running decode stays
    /// alive so its raster/source owner can share it with the visible request.
    package func prepareVisibleLoad(of assetID: URL) {
        targetReconciliationTask?.cancel()
        guard let flight = flights[assetID], flight.phase == .resolving else { return }
        flight.task.cancel()
        flights[assetID] = nil
    }

    private func requestPrefetch(_ asset: ImageAsset, fingerprint: String) {
        let assetID = asset.id
        if let flight = flights[assetID] {
            guard flight.sourceFingerprint != fingerprint else { return }
            flight.task.cancel()
            flights[assetID] = nil
        }
        guard admittedFingerprints[assetID] != fingerprint else { return }
        admittedFingerprints[assetID] = nil

        let flightID = UUID()
        let task = Task(priority: .utility) { [weak self, memoryBudget, resolvePlan, prefetchAsset] in
            let outcome: PresentationPrefetchOutcome
            do {
                outcome = try await memoryBudget.withManagedWork(priority: .prefetch) { [weak self] token in
                    try Task.checkCancellation()
                    let plan = try await resolvePlan(asset)
                    try Task.checkCancellation()
                    guard await self?.beginPrefetch(assetID, flightID: flightID) == true else {
                        throw CancellationError()
                    }
                    return await prefetchAsset(asset, plan, token)
                }
            } catch {
                outcome = .cancelled
            }
            guard let self, flights[assetID]?.id == flightID else { return }
            flights[assetID] = nil
            if outcome == .admitted { admittedFingerprints[assetID] = fingerprint }
        }
        flights[assetID] = Flight(id: flightID, task: task, sourceFingerprint: fingerprint, phase: .resolving)
    }

    private func beginPrefetch(_ assetID: URL, flightID: UUID) -> Bool {
        guard flights[assetID]?.id == flightID else { return false }
        flights[assetID]?.phase = .prefetching
        return true
    }
}
