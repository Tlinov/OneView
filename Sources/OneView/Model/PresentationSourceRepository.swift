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
    typealias SystemPreviewSourceLoading = @Sendable (
        _ url: URL,
        _ priority: TaskPriority
    ) async throws -> SystemPreviewSource

    package static let shared = PresentationSourceRepository()

    package static func isolated() -> PresentationSourceRepository {
        PresentationSourceRepository()
    }

    struct SystemPreviewSource {
        static let defaultGeometry = ImageSourceGeometry.inferredPoints(
            CGSize(width: 900, height: 600)
        )
        static let warmFramePixelDimension = 1024

        let sourceGeometry: ImageSourceGeometry
        let sourceFingerprint: String
        let warmFrame: PassivePreviewArtifact?

        var measuredByteCost: Int {
            guard let warmFrame else { return 0 }
            return max(warmFrame.image.bytesPerRow * warmFrame.image.height, 1)
        }
    }

    enum Family: String, Hashable {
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

    struct SourceKey: Hashable {
        let fingerprint: String
        let family: Family
        let url: URL
    }

    enum SourceArtifact {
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
                max(document.sourceData.count, 1) + (document.vector?.byteCost ?? 0)
            case .video:
                nil
            case let .text(document):
                max(
                    document.source.utf8.count,
                    document.source.utf16.count * MemoryLayout<UInt16>.stride,
                    1
                )
            case let .systemPreview(source):
                source.measuredByteCost
                    + MemoryLayout<SystemPreviewSource>.stride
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

    struct LoadedSource {
        let key: SourceKey
        let admissionID: UUID
        let artifact: SourceArtifact
    }

    enum CacheRetention {
        case measured(PresentationMemoryBudget.ArtifactID)
        case opaqueVideo
    }

    struct CachedSource {
        let loaded: LoadedSource
        let retention: CacheRetention
    }

    struct SourceFlight {
        let id: UUID
        let url: URL
        let pendingLoad: PendingSourceLoad<LoadedSource>
        let task: Task<Void, Never>
        let demand: SourceDemand
        var priority: TaskPriority
        var workToken: PresentationMemoryBudget.WorkToken?
    }

    struct PreparationDependencies {
        let textDocumentLoader: TextDocumentLoading
        let videoSourceLoader: VideoSourceLoading
        let systemPreviewSourceLoader: SystemPreviewSourceLoading
        let resourceBudget: PresentationMemoryBudget
    }

    let textDocumentLoader: TextDocumentLoading
    let videoSourceLoader: VideoSourceLoading
    let systemPreviewSourceLoader: SystemPreviewSourceLoading
    let resourceBudget: PresentationMemoryBudget
    let resourceOwnerID = UUID()
    var cache: [SourceKey: CachedSource] = [:]
    var flights: [SourceKey: SourceFlight] = [:]
    var videoNeighborLease: VideoNeighborTargetLease?
    var pressureReleaseRegistered = false

    init(
        textDocumentLoader: TextDocumentLoading? = nil,
        videoSourceLoader: VideoSourceLoading? = nil,
        systemPreviewSourceLoader: SystemPreviewSourceLoading? = nil,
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
        self.systemPreviewSourceLoader = systemPreviewSourceLoader ?? { url, priority in
            try await SystemPreviewSourceLoader().load(
                url,
                priority: priority,
                memoryBudget: resourceBudget
            )
        }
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
