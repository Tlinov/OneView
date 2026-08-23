import CoreGraphics
import Foundation

/// The one cache for immutable, format-native source artifacts that can be
/// prepared before a neighboring file becomes visible. It retains source
/// bytes, metadata, and keyed assets; visible family controllers create their
/// native surfaces after take. Flights coalesce the same exact source only;
/// `PresentationMemoryBudget` alone orders and admits their working sets.
actor PresentationSourceRepository {
    typealias TextDocumentLoading = @Sendable (URL) async throws -> TextDocumentLoader.LoadedDocument
    typealias VideoSourceLoading = @Sendable (
        _ url: URL,
        _ priority: TaskPriority
    ) async throws -> VideoWarmSource

    static let shared = PresentationSourceRepository()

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

        var byteCost: Int {
            switch self {
            case let .pdf(metadata):
                metadata.byteCost
            case let .svg(document):
                max(document.sourceData.count, 1)
            case let .video(source):
                source.byteCost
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

    private struct CachedSource {
        let loaded: LoadedSource
        let artifactID: PresentationMemoryBudget.ArtifactID
    }

    private struct SourceFlight {
        let id: UUID
        let pendingLoad: PresentationSourcePendingLoad
        let task: Task<Void, Never>
        let priority: TaskPriority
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
        Task { await resourceBudget.retireOwner(resourceOwnerID) }
    }
}

extension PresentationSourceRepository {
    func prefetch(_ asset: ImageAsset, plan: PresentationPlan) async {
        guard Family(plan) != nil else { return }
        _ = try? await load(asset.url, plan: plan, priority: .utility)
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
        let loaded = try await load(url, plan: plan, priority: .userInitiated)
        if let cached = cache[loaded.key], cached.loaded.admissionID == loaded.admissionID {
            cache[loaded.key] = nil
            await resourceBudget.removeArtifact(cached.artifactID)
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
        if let cached = cache[key] {
            await resourceBudget.touch(cached.artifactID)
            return cached.loaded
        }
        if let flight = flights[key] {
            if priority > flight.priority {
                flight.task.cancel()
                flights[key] = nil
                await flight.pendingLoad.resolve(.failure(CancellationError()))
                return try await load(url, plan: plan, priority: priority)
            }
            return try await flight.pendingLoad.value()
        }

        let flightID = UUID()
        let pendingLoad = PresentationSourcePendingLoad { [weak self] in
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
            pendingLoad: pendingLoad,
            task: task,
            priority: priority
        )
        return try await pendingLoad.value()
    }
}

private extension PresentationSourceRepository {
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
            let artifactID = PresentationMemoryBudget.ArtifactID(
                owner: resourceOwnerID,
                key: "\(canonicalKey.fingerprint)|\(canonicalKey.family.rawValue)|\(admissionID.uuidString)"
            )
            let replaced = cache.updateValue(CachedSource(
                loaded: loaded,
                artifactID: artifactID
            ), forKey: canonicalKey)
            if let replaced {
                await resourceBudget.removeArtifact(replaced.artifactID)
            }
            let admitted = await resourceBudget.admitArtifact(
                artifactID,
                cost: artifact.byteCost,
                retention: .neighbor
            ) { [weak self, admissionID] in
                await self?.evictFromBudget(canonicalKey, admissionID: admissionID)
            }
            if !admitted {
                evictFromBudget(canonicalKey, admissionID: admissionID)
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
