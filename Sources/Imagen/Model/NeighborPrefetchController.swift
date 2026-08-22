import Foundation

@MainActor
final class NeighborPrefetchController {
    typealias PrefetchAsset = @Sendable (_ asset: ImageAsset, _ maxPixelSize: Int) async -> Void

    private enum FlightState: Equatable {
        case scheduled
        case running
    }

    private struct Flight {
        let id: UUID
        let task: Task<Void, Never>
        let maxPixelSize: Int
        var state: FlightState
    }

    private let prefetchAsset: PrefetchAsset
    private var flights: [URL: Flight] = [:]
    private var completedDemands: [URL: Int] = [:]

    init(prefetchAsset: @escaping PrefetchAsset) {
        self.prefetchAsset = prefetchAsset
    }

    convenience init(
        pipeline: RasterPipeline,
        presentationResolver: PresentationResolver = PresentationResolver(),
        sourceRepository: PresentationSourceRepository = .shared
    ) {
        self.init { asset, maxPixelSize in
            guard let plan = try? await presentationResolver.resolve(asset.url) else { return }
            switch plan {
            case .raster:
                await pipeline.prefetch(asset, maxPixelSize: maxPixelSize)
            case .pdf, .svg, .video, .text, .systemPreview:
                await sourceRepository.prefetch(
                    asset,
                    plan: plan,
                    maxPixelSize: maxPixelSize
                )
            }
        }
    }

    func prefetch(catalog: [ImageAsset], selectedIndex: Int?, maxPixelSize: Int) {
        let assets = neighboringAssets(in: catalog, selectedIndex: selectedIndex)
        let targetIDs = Set(assets.map(\.id))
        let selectedID = selectedIndex.flatMap { catalog.indices.contains($0) ? catalog[$0].id : nil }
        let obsoleteFlights = flights.filter { !targetIDs.contains($0.key) }
        for (assetID, flight) in obsoleteFlights {
            if assetID == selectedID, flight.state == .running { continue }
            flight.task.cancel()
            flights[assetID] = nil
            completedDemands[assetID] = nil
        }
        for assetID in Array(completedDemands.keys) where !targetIDs.contains(assetID) {
            completedDemands[assetID] = nil
        }

        let demand = min(
            max(maxPixelSize, ImageRenderPolicy.prefetchMaxPixelSize),
            ImageRenderPolicy.maximumCacheablePrefetchPixelSize
        )
        for asset in assets {
            let previousDemand = max(
                flights[asset.id]?.maxPixelSize ?? 0,
                completedDemands[asset.id] ?? 0
            )
            if previousDemand >= demand { continue }
            flights[asset.id]?.task.cancel()
            let assetID = asset.id
            let flightID = UUID()
            let task = Task(priority: .utility) { [weak self, prefetchAsset] in
                await Task.yield()
                guard let self, !Task.isCancelled else { return }
                markRunning(assetID, flightID: flightID)
                guard !Task.isCancelled else {
                    finish(assetID, flightID: flightID, demand: demand, completed: false)
                    return
                }
                await prefetchAsset(asset, demand)
                finish(
                    assetID,
                    flightID: flightID,
                    demand: demand,
                    completed: !Task.isCancelled
                )
            }
            flights[assetID] = Flight(
                id: flightID,
                task: task,
                maxPixelSize: demand,
                state: .scheduled
            )
        }
    }

    /// Selection promotion closes the scheduling race: a queued prefetch is
    /// cancelled before the visible load starts, while an already-running one
    /// remains alive so RasterPipeline can coalesce with it.
    func prepareVisibleLoad(of assetID: URL) {
        guard let flight = flights[assetID], flight.state == .scheduled else { return }
        flight.task.cancel()
        flights[assetID] = nil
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

    private func markRunning(_ assetID: URL, flightID: UUID) {
        guard var flight = flights[assetID], flight.id == flightID else { return }
        flight.state = .running
        flights[assetID] = flight
    }

    private func finish(
        _ assetID: URL,
        flightID: UUID,
        demand: Int,
        completed: Bool
    ) {
        guard flights[assetID]?.id == flightID else { return }
        flights[assetID] = nil
        if completed {
            completedDemands[assetID] = max(completedDemands[assetID] ?? 0, demand)
        }
    }
}
