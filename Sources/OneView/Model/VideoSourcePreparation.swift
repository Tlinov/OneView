@preconcurrency import AVFoundation
import CoreGraphics
import Foundation

/// One revision of the two file-adjacent targets owned by the neighbor
/// prefetch lifecycle. The repository uses it only for opaque warmed video.
struct VideoNeighborTargetLease {
    let ownerID: UUID
    let revision: UInt64
    let targets: Set<URL>
    let retiresOwner: Bool

    init(
        ownerID: UUID,
        revision: UInt64,
        targets: Set<URL>,
        retiresOwner: Bool = false
    ) {
        self.ownerID = ownerID
        self.revision = revision
        self.targets = targets
        self.retiresOwner = retiresOwner
    }
}

enum VideoPlaybackError: LocalizedError {
    case unreadable

    var errorDescription: String? {
        OneViewL10n.string("error.open_video")
    }
}

struct VideoPreparationMemoryPolicy {
    static let standard = VideoPreparationMemoryPolicy(
        reservedWorkingBytes: 16 * 1024 * 1024
    )

    let reservedWorkingBytes: Int

    init(reservedWorkingBytes: Int) {
        self.reservedWorkingBytes = max(reservedWorkingBytes, 1)
    }
}

/// A neighboring video's exact, already-keyed AVFoundation source.
///
/// Warming loads keys on one `AVURLAsset`. Selection transfers that same asset
/// to the visible `AVPlayerItem`, where the playback engine begins its
/// lifecycle. AVFoundation's retained source state is opaque, so its warm
/// lifetime is bounded by the two neighbor-target leases rather than a
/// fabricated byte estimate.
struct VideoWarmSource: @unchecked Sendable {
    let url: URL
    let asset: AVURLAsset
    let sourceFingerprint: String
    let pixelSize: CGSize
    let duration: TimeInterval

    static func load(
        _ url: URL,
        priority: TaskPriority = Task.currentPriority,
        memoryBudget: PresentationMemoryBudget = .shared,
        memoryPolicy: VideoPreparationMemoryPolicy = .standard
    ) async throws -> VideoWarmSource {
        try await VideoSourcePreparation.load(
            url,
            priority: priority,
            memoryBudget: memoryBudget,
            memoryPolicy: memoryPolicy
        )
    }

    func makePreparedSource(for requestedURL: URL) throws -> VideoPreparedSource {
        try Task.checkCancellation()
        let requestedURL = requestedURL.standardizedFileURL
        guard requestedURL == url,
              sourceFingerprint == FileContentFingerprint.make(for: requestedURL)
        else {
            throw PresentationPreparationError.sourceChangedDuringPreparation
        }
        return VideoPreparedSource(
            url: url,
            asset: asset,
            sourceFingerprint: sourceFingerprint,
            pixelSize: pixelSize,
            duration: duration
        )
    }
}

struct VideoPreparedSource: @unchecked Sendable {
    let url: URL
    let asset: AVURLAsset
    let sourceFingerprint: String
    let pixelSize: CGSize
    let duration: TimeInterval

    static func load(
        _ url: URL,
        priority: TaskPriority = Task.currentPriority,
        memoryBudget: PresentationMemoryBudget = .shared,
        memoryPolicy: VideoPreparationMemoryPolicy = .standard
    ) async throws -> VideoPreparedSource {
        let source = try await VideoWarmSource.load(
            url,
            priority: priority,
            memoryBudget: memoryBudget,
            memoryPolicy: memoryPolicy
        )
        return try source.makePreparedSource(for: url)
    }
}

enum VideoSourcePreparation {
    static func load(
        _ url: URL,
        priority: TaskPriority,
        memoryBudget: PresentationMemoryBudget,
        memoryPolicy: VideoPreparationMemoryPolicy
    ) async throws -> VideoWarmSource {
        try await memoryBudget.withReservation(
            cost: memoryPolicy.reservedWorkingBytes,
            priority: .init(taskPriority: priority)
        ) {
            try await loadWithinReservation(url)
        }
    }

    /// Callers that already reserved `VideoPreparationMemoryPolicy` use the
    /// same stable source owner without nesting another process reservation.
    static func loadWithinReservation(_ url: URL) async throws -> VideoWarmSource {
        try await PresentationInstrumentation.measure("PrepareSource") {
            try Task.checkCancellation()
            let url = url.standardizedFileURL
            let fingerprint = FileContentFingerprint.make(for: url)
            let asset = AVURLAsset(url: url)
            guard try await asset.load(.isPlayable),
                  let track = try await asset.loadTracks(withMediaType: .video).first
            else {
                throw VideoPlaybackError.unreadable
            }

            let duration = try await asset.load(.duration).seconds
            let naturalSize = try await track.load(.naturalSize)
            let transform = try await track.load(.preferredTransform)
            let transformed = CGRect(origin: .zero, size: naturalSize).applying(transform)
            let pixelSize = CGSize(
                width: abs(transformed.width),
                height: abs(transformed.height)
            )
            guard duration.isFinite, duration > 0,
                  pixelSize.width > 0, pixelSize.height > 0
            else {
                throw VideoPlaybackError.unreadable
            }
            guard fingerprint == FileContentFingerprint.make(for: url) else {
                throw PresentationPreparationError.sourceChangedDuringPreparation
            }

            try Task.checkCancellation()
            return VideoWarmSource(
                url: url,
                asset: asset,
                sourceFingerprint: fingerprint,
                pixelSize: pixelSize,
                duration: duration
            )
        }
    }
}
