import CoreGraphics
import Foundation

/// The one cache for immutable, format-native source artifacts that can be
/// prepared before a neighboring file becomes visible. It never creates a
/// WebView, PDFView, AVPlayer, or Quick Look surface.
actor PresentationSourceRepository {
    typealias TextDocumentLoading = @Sendable (URL) async throws -> TextDocumentLoader.LoadedDocument

    static let shared = PresentationSourceRepository()

    struct SystemPreviewSource: @unchecked Sendable {
        let sourceGeometry: ImageSourceGeometry
        fileprivate let previewImage: CGImage
    }

    struct PreparationSnapshot: Equatable {
        let running: Int
        let queued: Int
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
        case pdf(PDFPreparedSource)
        case svg(SVGDocument)
        case video(VideoPreparedSource)
        case text(TextDocumentLoader.LoadedDocument)
        case systemPreview(SystemPreviewSource)

        var byteCost: Int {
            switch self {
            case let .pdf(source):
                Self.fileByteCost(source.url)
            case let .svg(document):
                max(document.sourceData.count, 1)
            case let .video(source):
                // AVFoundation does not expose AVURLAsset heap usage. A loaded
                // metadata source is charged a bounded share of its file size;
                // only two neighboring sources are requested by the caller.
                min(max(Self.fileByteCost(source.url), 256 * 1024), 8 * 1024 * 1024)
            case let .text(document):
                max(document.source.utf8.count, 1)
            case let .systemPreview(source):
                source.previewImage.bytesPerRow * source.previewImage.height
            }
        }

        private static func fileByteCost(_ url: URL) -> Int {
            let values = try? url.resourceValues(forKeys: [
                .fileAllocatedSizeKey,
                .fileSizeKey,
            ])
            return max(values?.fileAllocatedSize ?? values?.fileSize ?? 0, 1)
        }
    }

    fileprivate struct LoadedSource: @unchecked Sendable {
        let key: SourceKey
        let admissionID: UUID
        let artifact: SourceArtifact
    }

    private struct CachedSource {
        let loaded: LoadedSource
        let artifactID: PresentationResourceBudget.ArtifactID
        var accessSequence: UInt64
    }

    private enum FlightState {
        case queued
        case running(Task<Void, Never>)
    }

    private struct SourceFlight {
        let id: UUID
        let url: URL
        let plan: PresentationPlan
        let pendingLoad: PresentationSourcePendingLoad
        var priority: TaskPriority
        let sequence: UInt64
        var state: FlightState
    }

    private static let maximumCachedSources = 8
    private static let systemPreviewPixelSize = 512

    private let textDocumentLoader: TextDocumentLoading
    private let systemPreviewRenderer: QuickLookPreviewRenderer
    private let resourceBudget: PresentationResourceBudget
    private let maximumConcurrentPreparations: Int
    private let resourceOwnerID = UUID()
    private var cache: [SourceKey: CachedSource] = [:]
    private var flights: [SourceKey: SourceFlight] = [:]
    private var cacheAccessSequence: UInt64 = 0
    private var flightSequence: UInt64 = 0

    init(
        textDocumentLoader: @escaping TextDocumentLoading = {
            try await TextDocumentLoader.loadDocument($0)
        },
        systemPreviewRenderer: QuickLookPreviewRenderer = QuickLookPreviewRenderer(),
        resourceBudget: PresentationResourceBudget = .shared,
        maximumConcurrentPreparations: Int = 2
    ) {
        self.textDocumentLoader = textDocumentLoader
        self.systemPreviewRenderer = systemPreviewRenderer
        self.resourceBudget = resourceBudget
        self.maximumConcurrentPreparations = max(maximumConcurrentPreparations, 1)
    }

    deinit {
        let resourceBudget = resourceBudget
        let resourceOwnerID = resourceOwnerID
        Task { await resourceBudget.retireOwner(resourceOwnerID) }
    }
}

extension PresentationSourceRepository {
    func prefetch(
        _ asset: ImageAsset,
        plan: PresentationPlan,
        maxPixelSize _: Int
    ) async {
        guard Family(plan) != nil else { return }
        _ = try? await load(asset.url, plan: plan, priority: .utility)
    }

    func preparationSnapshot() -> PreparationSnapshot {
        PreparationSnapshot(
            running: runningFlightCount,
            queued: flights.count - runningFlightCount
        )
    }

    func takePDF(_ url: URL) async throws -> PDFPreparedSource {
        guard case let .pdf(source) = try await take(url, plan: .pdf) else {
            throw PresentationPreparationError.unsupported
        }
        return source
    }

    func takeSVG(_ url: URL) async throws -> SVGDocument {
        guard case let .svg(document) = try await take(url, plan: .svg) else {
            throw PresentationPreparationError.unsupported
        }
        return document
    }

    func takeVideo(_ url: URL) async throws -> VideoPreparedSource {
        guard case let .video(source) = try await take(url, plan: .video) else {
            throw PresentationPreparationError.unsupported
        }
        return source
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
        let loaded = try await load(url, plan: plan, priority: .userInitiated)
        if let cached = cache[loaded.key], cached.loaded.admissionID == loaded.admissionID {
            cache[loaded.key] = nil
            await resourceBudget.remove(cached.artifactID)
        }
        return loaded.artifact
    }

    private func load(
        _ url: URL,
        plan: PresentationPlan,
        priority: TaskPriority
    ) async throws -> LoadedSource {
        guard let family = Family(plan) else {
            throw PresentationPreparationError.unsupported
        }
        let url = url.standardizedFileURL
        let key = SourceKey(
            fingerprint: FileContentFingerprint.make(for: url),
            family: family
        )
        if var cached = cache[key] {
            cacheAccessSequence &+= 1
            cached.accessSequence = cacheAccessSequence
            cache[key] = cached
            await resourceBudget.touch(cached.artifactID)
            return cached.loaded
        }
        if var flight = flights[key] {
            if priority.rawValue > flight.priority.rawValue {
                flight.priority = priority
                flights[key] = flight
            }
            return try await flight.pendingLoad.value()
        }

        let flightID = UUID()
        let pendingLoad = PresentationSourcePendingLoad { [weak self] in
            await self?.cancelFlightIfUnobserved(key, flightID: flightID)
        }
        flightSequence &+= 1
        flights[key] = SourceFlight(
            id: flightID,
            url: url,
            plan: plan,
            pendingLoad: pendingLoad,
            priority: priority,
            sequence: flightSequence,
            state: .queued
        )
        startQueuedLoads()
        return try await pendingLoad.value()
    }
}

private extension PresentationSourceRepository {
    private func startQueuedLoads() {
        var availableSlots = maximumConcurrentPreparations - runningFlightCount
        while availableSlots > 0, let key = nextQueuedKey() {
            startLoad(for: key)
            availableSlots -= 1
        }
    }

    private var runningFlightCount: Int {
        flights.values.count { flight in
            if case .running = flight.state { return true }
            return false
        }
    }

    private func nextQueuedKey() -> SourceKey? {
        flights
            .filter { if case .queued = $0.value.state { true } else { false } }
            .sorted { lhs, rhs in
                if lhs.value.priority.rawValue != rhs.value.priority.rawValue {
                    return lhs.value.priority.rawValue > rhs.value.priority.rawValue
                }
                return lhs.value.sequence < rhs.value.sequence
            }
            .first?
            .key
    }

    private func startLoad(for key: SourceKey) {
        guard var flight = flights[key], case .queued = flight.state else { return }
        let textDocumentLoader = textDocumentLoader
        let systemPreviewRenderer = systemPreviewRenderer
        let flightID = flight.id
        let url = flight.url
        let plan = flight.plan
        let priority = flight.priority
        let task = Task(priority: priority) { [self] in
            let result: Result<SourceArtifact, Error>
            do {
                result = try await .success(Self.prepare(
                    url,
                    plan: plan,
                    priority: priority,
                    textDocumentLoader: textDocumentLoader,
                    systemPreviewRenderer: systemPreviewRenderer
                ))
            } catch {
                result = .failure(error)
            }
            await completeLoad(result, key: key, flightID: flightID)
        }
        flight.state = .running(task)
        flights[key] = flight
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
            let admissionID = UUID()
            let loaded = LoadedSource(
                key: key,
                admissionID: admissionID,
                artifact: artifact
            )
            let artifactID = PresentationResourceBudget.ArtifactID(
                owner: resourceOwnerID,
                key: "\(key.fingerprint)|\(key.family.rawValue)|\(admissionID.uuidString)"
            )
            cacheAccessSequence &+= 1
            cache[key] = CachedSource(
                loaded: loaded,
                artifactID: artifactID,
                accessSequence: cacheAccessSequence
            )
            let admitted = await resourceBudget.admit(
                artifactID,
                cost: artifact.byteCost,
                retention: .neighbor
            ) { [weak self, admissionID] in
                await self?.evictFromBudget(key, admissionID: admissionID)
            }
            if admitted {
                await pruneCacheIfNeeded()
            } else {
                evictFromBudget(key, admissionID: admissionID)
            }
            resolved = .success(loaded)
        case let .failure(error):
            resolved = .failure(error)
        }

        await flight.pendingLoad.resolve(resolved)
        if flights[key]?.id == flightID {
            flights[key] = nil
            startQueuedLoads()
        }
    }

    private func cancelFlightIfUnobserved(_ key: SourceKey, flightID: UUID) async {
        guard let flight = flights[key], flight.id == flightID,
              await !flight.pendingLoad.hasWaiters
        else { return }
        guard let current = flights[key], current.id == flightID else { return }
        if case let .running(task) = current.state {
            task.cancel()
        }
        flights[key] = nil
        await current.pendingLoad.resolve(.failure(CancellationError()))
        startQueuedLoads()
    }

    private func pruneCacheIfNeeded() async {
        guard cache.count > Self.maximumCachedSources else { return }
        let removalCount = cache.count - Self.maximumCachedSources
        let oldestKeys = cache
            .sorted { $0.value.accessSequence < $1.value.accessSequence }
            .prefix(removalCount)
            .map(\.key)
        for key in oldestKeys {
            if let cached = cache.removeValue(forKey: key) {
                await resourceBudget.remove(cached.artifactID)
            }
        }
    }

    private func evictFromBudget(_ key: SourceKey, admissionID: UUID) {
        guard cache[key]?.loaded.admissionID == admissionID else { return }
        cache[key] = nil
    }

    private static func prepare(
        _ url: URL,
        plan: PresentationPlan,
        priority: TaskPriority,
        textDocumentLoader: @escaping TextDocumentLoading,
        systemPreviewRenderer: QuickLookPreviewRenderer
    ) async throws -> SourceArtifact {
        switch plan {
        case .raster:
            throw PresentationPreparationError.unsupported
        case .pdf:
            return try await .pdf(PDFPreparedSource.load(url, priority: priority))
        case .svg:
            return try await .svg(SVGDocumentLoader.load(url, priority: priority))
        case .video:
            return try await .video(VideoPreparedSource.load(url))
        case .text:
            return try await .text(textDocumentLoader(url))
        case .systemPreview:
            let preview = try await systemPreviewRenderer.render(
                url,
                itemIndex: 0,
                maxPixelSize: systemPreviewPixelSize,
                priority: priority
            )
            return .systemPreview(SystemPreviewSource(
                sourceGeometry: preview.sourceGeometry,
                previewImage: preview.image
            ))
        }
    }
}

private actor PresentationSourcePendingLoad {
    typealias NoWaiters = @Sendable () async -> Void

    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<PresentationSourceRepository.LoadedSource, Error>
    }

    private var result: Result<PresentationSourceRepository.LoadedSource, Error>?
    private var waiters: [Waiter] = []
    private let onNoWaiters: NoWaiters

    init(onNoWaiters: @escaping NoWaiters) {
        self.onNoWaiters = onNoWaiters
    }

    var hasWaiters: Bool {
        !waiters.isEmpty
    }

    func value() async throws -> PresentationSourceRepository.LoadedSource {
        try Task.checkCancellation()
        if let result { return try result.get() }

        let id = UUID()
        let source = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiters.append(Waiter(id: id, continuation: continuation))
            }
        } onCancel: {
            Task { await self.cancel(waiterID: id) }
        }
        try Task.checkCancellation()
        return source
    }

    func resolve(_ result: Result<PresentationSourceRepository.LoadedSource, Error>) {
        guard self.result == nil else { return }
        self.result = result
        let continuations = waiters.map(\.continuation)
        waiters.removeAll(keepingCapacity: false)
        continuations.forEach { $0.resume(with: result) }
    }

    private func cancel(waiterID: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == waiterID }) else { return }
        waiters.remove(at: index).continuation.resume(throwing: CancellationError())
        if waiters.isEmpty, result == nil {
            Task { await onNoWaiters() }
        }
    }
}
