import CoreGraphics
import Foundation

/// The one cache for immutable, format-native source artifacts that can be
/// prepared before a neighboring file becomes visible. Visible controllers create their
/// native surfaces after take. Flights coalesce the same exact source only;
/// `PresentationMemoryBudget` alone orders and admits their working sets.
package actor PresentationSourceRepository {
    typealias TextDocumentLoading = @Sendable (URL) async throws -> TextDocumentLoader.LoadedDocument
    typealias VideoSourceLoading = @Sendable (
        _ url: URL,
        _ priority: TaskPriority
    ) async throws -> VideoWarmSource

    package static let shared = PresentationSourceRepository()

    package static func isolated() -> PresentationSourceRepository {
        PresentationSourceRepository()
    }

    struct SystemPreviewSource {
        let sourceGeometry: ImageSourceGeometry
        let sourceFingerprint: String
    }

    fileprivate enum Family: String, Hashable {
        case pdf
        case svg
        case video
        case text
        case systemPreview

        init?(_ plan: PresentationPlan) {
            switch plan {
            case .raster:
                return nil
            case .pdf:
                self = .pdf
            case .svg:
                self = .svg
            case .video:
                self = .video
            case .text:
                self = .text
            case .systemPreview:
                self = .systemPreview
            }
        }
    }

    fileprivate struct SourceKey: Hashable {
        let fingerprint: String
        let family: Family
    }

    fileprivate enum SourceArtifact: @unchecked Sendable {
        case pdf(PDFWarmMetadata)
        case svg(SVGPreparedSource)
        case video(VideoWarmSource)
        case text(TextDocumentLoader.LoadedDocument)
        case systemPreview(SystemPreviewSource)

        var measuredByteCost: Int? {
            switch self {
            case let .pdf(metadata):
                metadata.byteCost
            case let .svg(document):
                max(document.sourceData.count, 1)
            case .video:
                nil
            case let .text(document):
                max(
                    document.source.utf8.count,
                    document.source.utf16.count * MemoryLayout<UInt16>.stride,
                    1
                )
            case let .systemPreview(source):
                MemoryLayout<SystemPreviewSource>.stride
                    + source.sourceFingerprint.utf8.count
            }
        }

        var sourceFingerprint: String {
            switch self {
            case let .pdf(metadata):
                metadata.sourceFingerprint
            case let .svg(source):
                source.sourceFingerprint
            case let .text(document):
                document.fileSnapshot.fingerprint
            case let .video(source):
                source.sourceFingerprint
            case let .systemPreview(source):
                source.sourceFingerprint
            }
        }
    }

    fileprivate struct LoadedSource: @unchecked Sendable {
        let key: SourceKey
        let admissionID: UUID
        let artifact: SourceArtifact
    }

    private enum CacheRetention {
        case measured(PresentationMemoryBudget.ArtifactID)
        case opaqueVideo
    }

    private struct CachedSource {
        let loaded: LoadedSource
        let retention: CacheRetention
    }

    private struct SourceFlight {
        let id: UUID
        let url: URL
        let pendingLoad: PendingSourceLoad<LoadedSource>
        let task: Task<Void, Never>
        let priority: TaskPriority
        let workToken: PresentationMemoryBudget.WorkToken?
    }

    private struct PreparationDependencies {
        let textDocumentLoader: TextDocumentLoading
        let videoSourceLoader: VideoSourceLoading
        let systemPreviewRenderer: QuickLookPreviewRenderer
        let resourceBudget: PresentationMemoryBudget
    }

    private static let systemPreviewPixelSize = 512

    private let textDocumentLoader: TextDocumentLoading
    private let videoSourceLoader: VideoSourceLoading
    private let systemPreviewRenderer: QuickLookPreviewRenderer
    private let resourceBudget: PresentationMemoryBudget
    private let resourceOwnerID = UUID()
    private var cache: [SourceKey: CachedSource] = [:]
    private var flights: [SourceKey: SourceFlight] = [:]
    private var videoNeighborLease: VideoNeighborTargetLease?
    private var pressureReleaseRegistered = false

    init(
        textDocumentLoader: TextDocumentLoading? = nil,
        videoSourceLoader: VideoSourceLoading? = nil,
        systemPreviewRenderer: QuickLookPreviewRenderer = QuickLookPreviewRenderer(),
        resourceBudget: PresentationMemoryBudget = .shared
    ) {
        self.textDocumentLoader = textDocumentLoader ?? { url in
            try await TextDocumentLoader.loadDocument(url, memoryBudget: resourceBudget)
        }
        self.videoSourceLoader = videoSourceLoader ?? { url, priority in
            try await VideoWarmSource.load(
                url,
                priority: priority,
                memoryBudget: resourceBudget
            )
        }
        self.systemPreviewRenderer = systemPreviewRenderer
        self.resourceBudget = resourceBudget
    }

    deinit {
        let resourceBudget = resourceBudget
        let resourceOwnerID = resourceOwnerID
        Task {
            await resourceBudget.retireOwner(resourceOwnerID)
            await resourceBudget.removePressureRelease(owner: resourceOwnerID)
        }
    }
}

extension PresentationSourceRepository {
    /// Replaces the sole opaque-video lease with the neighbor controller's
    /// current two targets. Revisions make rapid target changes monotonic even
    /// when their actor hops complete out of order.
    func reconcileVideoNeighborTargets(_ lease: VideoNeighborTargetLease) async {
        let targets = Set(lease.targets.map(\.standardizedFileURL))
        guard targets.count <= 2 else {
            assertionFailure("Neighbor video retention accepts at most two targets")
            return
        }
        let isStaleRevision = videoNeighborLease?.ownerID == lease.ownerID
            && (videoNeighborLease?.revision ?? 0) >= lease.revision
        if isStaleRevision { return }
        let retiresAnotherOwner = lease.retiresOwner
            && videoNeighborLease?.ownerID != lease.ownerID
        if retiresAnotherOwner { return }

        await ensurePressureReleaseRegistered()
        videoNeighborLease = VideoNeighborTargetLease(
            ownerID: lease.ownerID,
            revision: lease.revision,
            targets: targets
        )
        await retireOpaqueVideoSources(outside: targets)
        await cancelOpaqueVideoPrefetchFlights(outside: targets)
    }

    @discardableResult
    func prefetch(
        _ asset: ImageAsset,
        plan: PresentationPlan,
        workToken: PresentationMemoryBudget.WorkToken? = nil
    ) async -> PresentationPrefetchOutcome {
        guard Family(plan) != nil else { return .failed }
        if let workToken {
            return await prefetchWithinManagedWork(
                asset,
                plan: plan,
                workToken: workToken
            )
        }
        do {
            return try await resourceBudget.withManagedWork(priority: .prefetch) { token in
                await self.prefetchWithinManagedWork(
                    asset,
                    plan: plan,
                    workToken: token
                )
            }
        } catch is CancellationError {
            return .cancelled
        } catch {
            return Task.isCancelled ? .cancelled : .failed
        }
    }

    func takePDF(_ url: URL) async throws -> PDFPreparedSource {
        guard case let .pdf(metadata) = try await take(url, plan: .pdf) else {
            throw PresentationPreparationError.unsupported
        }
        return try PDFPreparedSource(
            url: url,
            metadata: metadata,
            memoryBudget: resourceBudget
        )
    }

    func takeSVG(_ url: URL) async throws -> SVGPreparedSource {
        guard case let .svg(document) = try await take(url, plan: .svg) else {
            throw PresentationPreparationError.unsupported
        }
        return document
    }

    func takeVideo(_ url: URL) async throws -> VideoPreparedSource {
        for attempt in 0 ..< 2 {
            guard case let .video(source) = try await take(url, plan: .video) else {
                throw PresentationPreparationError.unsupported
            }
            do {
                return try source.makePreparedSource(for: url)
            } catch PresentationPreparationError.sourceChangedDuringPreparation where attempt == 0 {
                continue
            }
        }
        throw PresentationPreparationError.sourceChangedDuringPreparation
    }

    func takeText(
        _ url: URL,
        format: TextDocumentFormat
    ) async throws -> TextDocumentLoader.LoadedDocument {
        guard case let .text(document) = try await take(url, plan: .text(format)) else {
            throw PresentationPreparationError.unsupported
        }
        return document
    }

    func takeSystemPreview(_ url: URL) async throws -> SystemPreviewSource {
        guard case let .systemPreview(source) = try await take(url, plan: .systemPreview) else {
            throw PresentationPreparationError.unsupported
        }
        return source
    }

    private func take(_ url: URL, plan: PresentationPlan) async throws -> SourceArtifact {
        let loaded = try await load(
            url,
            plan: plan,
            priority: .userInitiated,
            workToken: nil
        )
        if let cached = cache[loaded.key], cached.loaded.admissionID == loaded.admissionID {
            cache[loaded.key] = nil
            if case let .measured(artifactID) = cached.retention {
                await resourceBudget.removeArtifact(artifactID)
            }
        }
        return loaded.artifact
    }

    private func load(
        _ url: URL,
        plan: PresentationPlan,
        priority: TaskPriority,
        workToken: PresentationMemoryBudget.WorkToken?
    ) async throws -> LoadedSource {
        guard let family = Family(plan) else { throw PresentationPreparationError.unsupported }
        let url = url.standardizedFileURL
        let key = SourceKey(
            fingerprint: FileContentFingerprint.make(for: url),
            family: family
        )
        if family == .video { retireStaleOpaqueVideoSource(for: url, keeping: key) }
        if let cached = cache[key] {
            if case let .measured(artifactID) = cached.retention {
                await resourceBudget.touch(artifactID)
            }
            return cached.loaded
        }
        if let flight = flights[key] {
            if priority > flight.priority {
                flight.task.cancel()
                flights[key] = nil
                await flight.pendingLoad.resolve(.failure(CancellationError()))
                return try await load(
                    url,
                    plan: plan,
                    priority: priority,
                    workToken: workToken
                )
            }
            return try await flight.pendingLoad.value()
        }

        let flightID = UUID()
        let pendingLoad = PendingSourceLoad<LoadedSource> { [weak self] in
            await self?.cancelFlightIfUnobserved(key, flightID: flightID)
        }
        let dependencies = PreparationDependencies(
            textDocumentLoader: textDocumentLoader,
            videoSourceLoader: videoSourceLoader,
            systemPreviewRenderer: systemPreviewRenderer,
            resourceBudget: resourceBudget
        )
        let task = Task(priority: priority) { [self] in
            let result: Result<SourceArtifact, Error>
            do {
                result = try await .success(Self.prepare(
                    url,
                    plan: plan,
                    priority: priority,
                    dependencies: dependencies
                ))
            } catch {
                result = .failure(error)
            }
            await completeLoad(result, key: key, flightID: flightID)
        }
        flights[key] = SourceFlight(
            id: flightID,
            url: url,
            pendingLoad: pendingLoad,
            task: task,
            priority: priority,
            workToken: workToken
        )
        return try await pendingLoad.value()
    }
}

private extension PresentationSourceRepository {
    func prefetchWithinManagedWork(
        _ asset: ImageAsset,
        plan: PresentationPlan,
        workToken: PresentationMemoryBudget.WorkToken
    ) async -> PresentationPrefetchOutcome {
        do {
            let loaded = try await load(
                asset.url,
                plan: plan,
                priority: .utility,
                workToken: workToken
            )
            try Task.checkCancellation()
            guard cache[loaded.key]?.loaded.admissionID == loaded.admissionID else {
                return .failed
            }
            return .admitted
        } catch is CancellationError {
            return .cancelled
        } catch {
            return Task.isCancelled ? .cancelled : .failed
        }
    }

    private func completeLoad(
        _ result: Result<SourceArtifact, Error>,
        key: SourceKey,
        flightID: UUID
    ) async {
        guard let flight = flights[key], flight.id == flightID else { return }
        let resolved: Result<LoadedSource, Error>
        switch result {
        case let .success(artifact):
            let canonicalKey = SourceKey(
                fingerprint: artifact.sourceFingerprint,
                family: key.family
            )
            let admissionID = UUID()
            let loaded = LoadedSource(
                key: canonicalKey,
                admissionID: admissionID,
                artifact: artifact
            )
            if case let .video(source) = artifact {
                await retainOpaqueVideoIfLeased(
                    loaded,
                    source: source,
                    workToken: flight.workToken
                )
            } else if let measuredByteCost = artifact.measuredByteCost {
                await retainMeasuredSource(
                    loaded,
                    byteCost: measuredByteCost,
                    workToken: flight.workToken
                )
            }
            resolved = .success(loaded)
        case let .failure(error):
            resolved = .failure(error)
        }

        if flights[key]?.id == flightID {
            flights[key] = nil
        }
        await flight.pendingLoad.resolve(resolved)
    }

    private func cancelFlightIfUnobserved(_ key: SourceKey, flightID: UUID) async {
        guard let flight = flights[key], flight.id == flightID,
              await !flight.pendingLoad.hasWaiters
        else { return }
        guard let current = flights[key], current.id == flightID else { return }
        current.task.cancel()
        flights[key] = nil
        await current.pendingLoad.resolve(.failure(CancellationError()))
    }

    private func retainMeasuredSource(
        _ loaded: LoadedSource,
        byteCost: Int,
        workToken: PresentationMemoryBudget.WorkToken?
    ) async {
        let artifactID = PresentationMemoryBudget.ArtifactID(
            owner: resourceOwnerID,
            key: "\(loaded.key.fingerprint)|\(loaded.key.family.rawValue)|\(loaded.admissionID.uuidString)"
        )
        if let replaced = cache.updateValue(CachedSource(
            loaded: loaded,
            retention: .measured(artifactID)
        ), forKey: loaded.key) {
            await releaseCacheRetention(replaced.retention)
        }
        let admitted = await resourceBudget.admitArtifact(
            artifactID,
            cost: byteCost,
            retention: .neighbor,
            workToken: workToken
        ) { [weak self, admissionID = loaded.admissionID] in
            await self?.evictFromBudget(loaded.key, admissionID: admissionID)
        }
        if !admitted {
            evictFromBudget(loaded.key, admissionID: loaded.admissionID)
        }
    }

    private func retainOpaqueVideoIfLeased(
        _ loaded: LoadedSource,
        source: VideoWarmSource,
        workToken: PresentationMemoryBudget.WorkToken?
    ) async {
        guard let workToken,
              await resourceBudget.permitsRetainedPublication(for: workToken),
              videoNeighborLease?.targets.contains(source.url) == true
        else { return }

        retireStaleOpaqueVideoSource(for: source.url, keeping: loaded.key)
        guard videoNeighborLease?.targets.contains(source.url) == true else { return }
        if let replaced = cache.updateValue(CachedSource(
            loaded: loaded,
            retention: .opaqueVideo
        ), forKey: loaded.key) {
            await releaseCacheRetention(replaced.retention)
        }
    }

    private func ensurePressureReleaseRegistered() async {
        guard !pressureReleaseRegistered else { return }
        pressureReleaseRegistered = true
        await resourceBudget.registerPressureRelease(owner: resourceOwnerID) { [weak self] in
            await self?.releaseOpaqueVideoSourcesForPressure()
        }
    }

    private func releaseOpaqueVideoSourcesForPressure() async {
        await retireOpaqueVideoSources(outside: [])
        await cancelOpaqueVideoPrefetchFlights(outside: [])
    }

    private func retireOpaqueVideoSources(outside targets: Set<URL>) async {
        let obsolete = cache.compactMap { key, cached -> SourceKey? in
            guard case let .video(source) = cached.loaded.artifact,
                  !targets.contains(source.url)
            else { return nil }
            return key
        }
        for key in obsolete {
            guard let cached = cache.removeValue(forKey: key) else { continue }
            await releaseCacheRetention(cached.retention)
        }
    }

    private func retireStaleOpaqueVideoSource(for url: URL, keeping key: SourceKey) {
        let staleKeys = cache.compactMap { candidateKey, cached -> SourceKey? in
            guard candidateKey != key,
                  case let .video(source) = cached.loaded.artifact,
                  source.url == url
            else { return nil }
            return candidateKey
        }
        for staleKey in staleKeys {
            cache[staleKey] = nil
        }
    }

    private func cancelOpaqueVideoPrefetchFlights(outside targets: Set<URL>) async {
        let obsolete = flights.filter { key, flight in
            key.family == .video
                && flight.workToken != nil
                && !targets.contains(flight.url)
        }
        for (key, flight) in obsolete {
            guard flights[key]?.id == flight.id else { continue }
            flight.task.cancel()
            flights[key] = nil
            await flight.pendingLoad.resolve(.failure(CancellationError()))
        }
    }

    private func releaseCacheRetention(_ retention: CacheRetention) async {
        guard case let .measured(artifactID) = retention else { return }
        await resourceBudget.removeArtifact(artifactID)
    }

    private func evictFromBudget(_ key: SourceKey, admissionID: UUID) {
        guard cache[key]?.loaded.admissionID == admissionID else { return }
        cache[key] = nil
    }

    private static func prepare(
        _ url: URL,
        plan: PresentationPlan,
        priority: TaskPriority,
        dependencies: PreparationDependencies
    ) async throws -> SourceArtifact {
        switch plan {
        case .raster:
            throw PresentationPreparationError.unsupported
        case .pdf:
            return try await .pdf(PDFWarmMetadata.load(
                url,
                priority: priority,
                memoryBudget: dependencies.resourceBudget
            ))
        case .svg:
            return try await .svg(SVGPreparedSourceLoader.load(
                url,
                priority: priority,
                memoryBudget: dependencies.resourceBudget
            ))
        case .video:
            return try await .video(dependencies.videoSourceLoader(url, priority))
        case .text:
            return try await .text(dependencies.textDocumentLoader(url))
        case .systemPreview:
            return try await dependencies.resourceBudget.withReservation(
                cost: systemPreviewPixelSize * systemPreviewPixelSize * 4,
                priority: .init(taskPriority: priority)
            ) {
                let sourceFingerprint = FileContentFingerprint.make(for: url)
                let preview = try await dependencies.systemPreviewRenderer.render(
                    url,
                    itemIndex: 0,
                    maxPixelSize: systemPreviewPixelSize,
                    priority: priority
                )
                guard sourceFingerprint == FileContentFingerprint.make(for: url) else {
                    throw PresentationPreparationError.sourceChangedDuringPreparation
                }
                return .systemPreview(SystemPreviewSource(
                    sourceGeometry: preview.sourceGeometry,
                    sourceFingerprint: sourceFingerprint
                ))
            }
        }
    }
}
