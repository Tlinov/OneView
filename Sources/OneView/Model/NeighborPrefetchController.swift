import Foundation

@MainActor
package final class NeighborPrefetchController {
    typealias ResolvePlan = @Sendable (ImageAsset) async throws -> PresentationPlan
    typealias IsRetained = @Sendable (ImageAsset, PresentationPlan, String) async -> Bool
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
        case visible
    }

    private struct Flight {
        let id: UUID
        let task: Task<Void, Never>
        let sourceFingerprint: String
        var phase: FlightPhase
    }

    private struct Admission {
        let fingerprint: String
        let plan: PresentationPlan
    }

    private let memoryBudget: PresentationMemoryBudget
    private let videoLeaseOwnerID = UUID()
    private let reconcileVideoNeighborTargets: ReconcileVideoNeighborTargets
    private let resolvePlan: ResolvePlan
    private let isRetained: IsRetained?
    private let prefetchAsset: PrefetchAsset
    private let needsDocument: @Sendable (URL, String) async -> Bool
    private let svgAdmitted: (@MainActor () async -> Void)?
    private var flights: [URL: Flight] = [:]
    private var admissions: [URL: Admission] = [:]
    private var videoLeaseRevision: UInt64 = 0
    private var targetReconciliationTask: Task<Void, Never>?

    init(
        memoryBudget: PresentationMemoryBudget = .shared,
        reconcileVideoNeighborTargets: @escaping ReconcileVideoNeighborTargets = { _ in },
        resolvePlan: @escaping ResolvePlan,
        isRetained: IsRetained? = nil,
        needsDocument: @escaping @Sendable (URL, String) async -> Bool = { _, _ in true },
        svgAdmitted: (@MainActor () async -> Void)? = nil,
        prefetchAsset: @escaping PrefetchAsset
    ) {
        self.memoryBudget = memoryBudget
        self.reconcileVideoNeighborTargets = reconcileVideoNeighborTargets
        self.resolvePlan = resolvePlan
        self.isRetained = isRetained
        self.needsDocument = needsDocument
        self.svgAdmitted = svgAdmitted
        self.prefetchAsset = prefetchAsset
    }

    package convenience init(
        pipeline: RasterPipeline,
        presentationResolver: PresentationResolver,
        sourceRepository: PresentationSourceRepository,
        svgAdmitted: (@MainActor () async -> Void)? = nil
    ) {
        self.init(
            memoryBudget: pipeline.resourceBudget,
            reconcileVideoNeighborTargets: { lease in
                await sourceRepository.reconcileVideoNeighborTargets(lease)
            },
            resolvePlan: { asset in
                try await presentationResolver.resolve(asset.url)
            },
            isRetained: { asset, plan, fingerprint in
                if plan == .raster {
                    return await pipeline.hasCachedPreview(asset, fingerprint: fingerprint)
                }
                return await sourceRepository.hasCachedSource(asset, plan: plan, fingerprint: fingerprint)
            },
            needsDocument: { url, fingerprint in
                await sourceRepository.needsSVGDocument(url, fingerprint: fingerprint)
            },
            svgAdmitted: svgAdmitted,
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
            if id == selectedID, flight.phase != .resolving { continue }
            flight.task.cancel()
            flights[id] = nil
        }
        for id in admissions.keys where !targets.contains(id) {
            admissions[id] = nil
        }

        reconcileTargets(targets, neighbors: neighbors)
    }

    private func reconcileTargets(_ targets: Set<URL>, neighbors: [ImageAsset]) {
        videoLeaseRevision &+= 1
        let lease = VideoNeighborTargetLease(
            ownerID: videoLeaseOwnerID, revision: videoLeaseRevision, targets: targets
        )
        targetReconciliationTask?.cancel()
        let reconcile = reconcileVideoNeighborTargets
        targetReconciliationTask = Task(priority: .utility) { [weak self, memoryBudget] in
            let epoch = await memoryBudget.pressureEpoch
            await reconcile(lease)
            var running: [(ImageAsset, Flight)] = []
            for asset in neighbors {
                guard !Task.isCancelled else { return }
                let fingerprint = await Self.fingerprint(for: asset.url)
                guard !Task.isCancelled, self?.videoLeaseRevision == lease.revision else { return }
                if let flight = self?.flights[asset.id], flight.sourceFingerprint == fingerprint {
                    running.append((asset, flight))
                } else {
                    await self?.ensurePrefetched(asset, fingerprint: fingerprint)
                }
            }
            for (asset, flight) in running {
                await flight.task.value
                guard await memoryBudget.pressureEpoch == epoch, !Task.isCancelled else { return }
                await self?.ensurePrefetched(asset, fingerprint: flight.sourceFingerprint)
            }
        }
    }

    private func ensurePrefetched(_ asset: ImageAsset, fingerprint: String) async {
        if let admission = admissions[asset.id], admission.fingerprint == fingerprint,
           await isRetained?(asset, admission.plan, fingerprint) == true { return }
        guard !Task.isCancelled else { return }
        requestPrefetch(asset, fingerprint: fingerprint)
    }

    @concurrent
    private static func fingerprint(for url: URL) async -> String {
        FileContentFingerprint.make(for: url)
    }

    /// Stop pending resolution before the visible load. A running decode stays
    /// alive so its raster/source owner can share it with the visible request.
    package func prepareVisibleLoad(of assetID: URL) {
        targetReconciliationTask?.cancel()
        guard let flight = flights[assetID] else { return }
        if flight.phase != .resolving {
            flights[assetID]?.phase = .visible
            return
        }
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
        admissions[assetID] = nil

        let flightID = UUID()
        let task = Task(priority: .utility) { [weak self, memoryBudget, resolvePlan, prefetchAsset, needsDocument] in
            let admission: Admission?
            do {
                admission = try await memoryBudget.withManagedWork(priority: .prefetch) { [weak self] token in
                    try Task.checkCancellation()
                    let plan = try await resolvePlan(asset)
                    try Task.checkCancellation()
                    guard await self?.beginPrefetch(assetID, flightID: flightID) == true else {
                        throw CancellationError()
                    }
                    guard await prefetchAsset(asset, plan, token) == .admitted else { return nil }
                    if plan == .svg, await needsDocument(assetID, fingerprint) {
                        try Task.checkCancellation()
                        await self?.prepareSVGIfCurrent(assetID, flightID: flightID)
                    }
                    return Admission(fingerprint: fingerprint, plan: plan)
                }
            } catch {
                admission = nil
            }
            guard let self, flights[assetID]?.id == flightID else { return }
            flights[assetID] = nil
            if isRetained != nil { admissions[assetID] = admission }
        }
        flights[assetID] = Flight(id: flightID, task: task, sourceFingerprint: fingerprint, phase: .resolving)
    }

    private func beginPrefetch(_ assetID: URL, flightID: UUID) -> Bool {
        guard flights[assetID]?.id == flightID else { return false }
        flights[assetID]?.phase = .prefetching
        return true
    }

    private func prepareSVGIfCurrent(_ assetID: URL, flightID: UUID) async {
        guard let flight = flights[assetID], flight.id == flightID, flight.phase == .prefetching else { return }
        await svgAdmitted?()
    }
}
