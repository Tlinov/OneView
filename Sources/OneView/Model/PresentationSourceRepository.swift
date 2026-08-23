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
        let priority: TaskPriority
        let workToken: PresentationMemoryBudget.WorkToken?
    }

    struct PreparationDependencies {
        let textDocumentLoader: TextDocumentLoading
        let videoSourceLoader: VideoSourceLoading
        let systemPreviewRenderer: QuickLookPreviewRenderer
        let resourceBudget: PresentationMemoryBudget
    }

    static let systemPreviewPixelSize = 512

    let textDocumentLoader: TextDocumentLoading
    let videoSourceLoader: VideoSourceLoading
    let systemPreviewRenderer: QuickLookPreviewRenderer
    let resourceBudget: PresentationMemoryBudget
    let resourceOwnerID = UUID()
    var cache: [SourceKey: CachedSource] = [:]
    var flights: [SourceKey: SourceFlight] = [:]
    var videoNeighborLease: VideoNeighborTargetLease?
    var pressureReleaseRegistered = false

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
