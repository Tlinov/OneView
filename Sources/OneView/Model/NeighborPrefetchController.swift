import Foundation

enum NeighborPrefetchDemand: Equatable {
    case raster(maxPixelSize: Int)
    case semantic

    func satisfies(_ requested: Self) -> Bool {
        switch (self, requested) {
        case let (.raster(available), .raster(required)):
            available >= required
        case (.semantic, .semantic):
            true
        case (.raster, .semantic), (.semantic, .raster):
            false
        }
    }

    func merging(_ other: Self) -> Self {
        switch (self, other) {
        case let (.raster(lhs), .raster(rhs)):
            .raster(maxPixelSize: max(lhs, rhs))
        case (.semantic, .semantic):
            .semantic
        case let (_, replacement):
            replacement
        }
    }
}

@MainActor
package final class NeighborPrefetchController {
    typealias ResolvePlan = @Sendable (ImageAsset) async throws -> PresentationPlan
    typealias PrefetchAsset = @Sendable (
        _ asset: ImageAsset,
        _ plan: PresentationPlan,
        _ demand: NeighborPrefetchDemand,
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
        var rasterMaxPixelSize: Int
        var demand: NeighborPrefetchDemand?
        var phase: FlightPhase
    }

    private struct CompletedDemand {
        let sourceFingerprint: String
        let demand: NeighborPrefetchDemand
    }

    private struct PrefetchReceipt {
        let demand: NeighborPrefetchDemand
        let outcome: PresentationPrefetchOutcome
    }

    private let memoryBudget: PresentationMemoryBudget
    private let videoLeaseOwnerID = UUID()
    private let reconcileVideoNeighborTargets: ReconcileVideoNeighborTargets
    private let resolvePlan: ResolvePlan
    private let prefetchAsset: PrefetchAsset
    private var flights: [URL: Flight] = [:]
    private var completedDemands: [URL: CompletedDemand] = [:]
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
            pipeline: pipeline,
            presentationResolver: presentationResolver,
            sourceRepository: sourceRepository,
            memoryBudget: .shared
        )
    }

    convenience init(
        pipeline: RasterPipeline,
        presentationResolver: PresentationResolver = PresentationResolver(),
        sourceRepository: PresentationSourceRepository = .shared,
        memoryBudget: PresentationMemoryBudget = .shared
    ) {
        self.init(
            memoryBudget: memoryBudget,
            reconcileVideoNeighborTargets: { lease in
                await sourceRepository.reconcileVideoNeighborTargets(lease)
            },
            resolvePlan: { asset in
                try await presentationResolver.resolve(asset.url)
            },
            prefetchAsset: { asset, plan, demand, workToken in
                switch (plan, demand) {
                case let (.raster, .raster(maxPixelSize)):
                    return await pipeline.prefetch(
                        asset,
                        maxPixelSize: maxPixelSize,
                        workToken: workToken
                    )
                case (.pdf, .semantic), (.svg, .semantic), (.video, .semantic),
                     (.text, .semantic), (.systemPreview, .semantic):
                    return await sourceRepository.prefetch(
                        asset,
                        plan: plan,
                        workToken: workToken
                    )
                case (.raster, .semantic), (.pdf, .raster), (.svg, .raster),
                     (.video, .raster), (.text, .raster), (.systemPreview, .raster):
                    assertionFailure("Neighbor prefetch demand must match its presentation family")
                    return .failed
                }
            }
        )
    }

    deinit {
        targetReconciliationTask?.cancel()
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

    package func prefetch(catalog: [ImageAsset], selectedIndex: Int?, maxPixelSize: Int) {
        let assets = neighboringAssets(in: catalog, selectedIndex: selectedIndex)
        let selectedID = selectedIndex.flatMap { catalog.indices.contains($0) ? catalog[$0].id : nil }
        reconcileTargets(Set(assets.map(\.id)), selectedID: selectedID)

        let rasterMaxPixelSize = min(
            max(maxPixelSize, ImageRenderPolicy.prefetchMaxPixelSize),
            ImageRenderPolicy.maximumCacheablePrefetchPixelSize
        )
        reconcileVideoTargetsThenPrefetch(
            assets,
            rasterMaxPixelSize: rasterMaxPixelSize
        )
    }

    private func reconcileVideoTargetsThenPrefetch(
        _ assets: [ImageAsset],
        rasterMaxPixelSize: Int
    ) {
        videoLeaseRevision &+= 1
        let lease = VideoNeighborTargetLease(
            ownerID: videoLeaseOwnerID,
            revision: videoLeaseRevision,
            targets: Set(assets.map(\.id))
        )
        targetReconciliationTask?.cancel()
        targetReconciliationTask = Task { @MainActor [weak self, reconcileVideoNeighborTargets] in
            await reconcileVideoNeighborTargets(lease)
            guard let self,
                  !Task.isCancelled,
                  videoLeaseRevision == lease.revision
            else { return }
            for asset in assets {
                requestPrefetch(
                    asset,
                    sourceFingerprint: FileContentFingerprint.make(for: asset.url),
                    rasterMaxPixelSize: rasterMaxPixelSize
                )
            }
        }
    }

    private func reconcileTargets(_ targetIDs: Set<URL>, selectedID: URL?) {
        let obsoleteFlights = flights.filter { !targetIDs.contains($0.key) }
        for (assetID, flight) in obsoleteFlights {
            if assetID == selectedID, flight.phase == .prefetching { continue }
            flight.task.cancel()
            flights[assetID] = nil
            completedDemands[assetID] = nil
        }
        for assetID in Array(completedDemands.keys) where !targetIDs.contains(assetID) {
            completedDemands[assetID] = nil
        }
    }

    private func requestPrefetch(
        _ asset: ImageAsset,
        sourceFingerprint: String,
        rasterMaxPixelSize: Int
    ) {
        if let flight = flights[asset.id], flight.sourceFingerprint != sourceFingerprint {
            flight.task.cancel()
            flights[asset.id] = nil
        }
        if let completed = completedDemands[asset.id], completed.sourceFingerprint != sourceFingerprint {
            completedDemands[asset.id] = nil
        }
        if var flight = flights[asset.id] {
            if flight.demand == .semantic { return }
            let request = NeighborPrefetchDemand.raster(maxPixelSize: rasterMaxPixelSize)
            if flight.demand?.satisfies(request) == true {
                return
            }
            if flight.phase == .resolving {
                flight.rasterMaxPixelSize = max(
                    flight.rasterMaxPixelSize,
                    rasterMaxPixelSize
                )
                flights[asset.id] = flight
                return
            }
            flight.task.cancel()
            flights[asset.id] = nil
        }
        if let completed = completedDemands[asset.id]?.demand {
            if completed == .semantic { return }
            if completed.satisfies(.raster(maxPixelSize: rasterMaxPixelSize)) { return }
        }
        schedule(
            asset,
            sourceFingerprint: sourceFingerprint,
            rasterMaxPixelSize: rasterMaxPixelSize
        )
    }

    /// Selection promotion closes the scheduling race: resolution that has
    /// not produced a family owner is cancelled before the visible load; an
    /// admitted prefetch remains alive so its raster/source owner can coalesce.
    package func prepareVisibleLoad(of assetID: URL) {
        guard let flight = flights[assetID], flight.phase == .resolving else { return }
        flight.task.cancel()
        flights[assetID] = nil
    }

    private func schedule(
        _ asset: ImageAsset,
        sourceFingerprint: String,
        rasterMaxPixelSize: Int
    ) {
        let assetID = asset.id
        let flightID = UUID()
        let memoryBudget = memoryBudget
        let task = Task(priority: .utility) { [weak self, resolvePlan, prefetchAsset] in
            guard let self, !Task.isCancelled else { return }
            let receipt: PrefetchReceipt
            do {
                receipt = try await memoryBudget.withManagedWork(priority: .prefetch) { token in
                    try Task.checkCancellation()
                    let plan = try await resolvePlan(asset)
                    try Task.checkCancellation()
                    guard let demand = await self.beginPrefetch(
                        assetID,
                        flightID: flightID,
                        plan: plan
                    ) else {
                        throw CancellationError()
                    }
                    let outcome = await prefetchAsset(asset, plan, demand, token)
                    return PrefetchReceipt(demand: demand, outcome: outcome)
                }
            } catch {
                finish(assetID, flightID: flightID, demand: nil, completed: false)
                return
            }
            finish(
                assetID,
                flightID: flightID,
                demand: receipt.demand,
                completed: receipt.outcome == .admitted
            )
        }
        flights[assetID] = Flight(
            id: flightID,
            task: task,
            sourceFingerprint: sourceFingerprint,
            rasterMaxPixelSize: rasterMaxPixelSize,
            demand: nil,
            phase: .resolving
        )
    }

    private func neighboringAssets(
        in catalog: [ImageAsset],
        selectedIndex: Int?
    ) -> [ImageAsset] {
        guard let selectedIndex else { return [] }
        return [selectedIndex - 1, selectedIndex + 1]
            .filter(catalog.indices.contains)
            .map { catalog[$0] }
    }

    private func beginPrefetch(
        _ assetID: URL,
        flightID: UUID,
        plan: PresentationPlan
    ) -> NeighborPrefetchDemand? {
        guard var flight = flights[assetID], flight.id == flightID else { return nil }
        let demand: NeighborPrefetchDemand = switch plan {
        case .raster:
            .raster(maxPixelSize: flight.rasterMaxPixelSize)
        case .pdf, .svg, .video, .text, .systemPreview:
            .semantic
        }
        if completedDemands[assetID]?.demand.satisfies(demand) == true {
            flights[assetID] = nil
            return nil
        }
        flight.demand = demand
        flight.phase = .prefetching
        flights[assetID] = flight
        return demand
    }

    private func finish(
        _ assetID: URL,
        flightID: UUID,
        demand: NeighborPrefetchDemand?,
        completed: Bool
    ) {
        guard let flight = flights[assetID], flight.id == flightID else { return }
        flights[assetID] = nil
        guard completed, let demand else { return }
        let merged = completedDemands[assetID]?.demand.merging(demand) ?? demand
        completedDemands[assetID] = CompletedDemand(
            sourceFingerprint: flight.sourceFingerprint,
            demand: merged
        )
    }
}
