@preconcurrency import AVFoundation
import CoreGraphics
import Foundation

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

struct VideoWarmMetadata {
    let url: URL
    let sourceFingerprint: String
    let pixelSize: CGSize
    let duration: TimeInterval

    var byteCost: Int {
        MemoryLayout<Self>.stride + sourceFingerprint.utf8.count
    }

    static func load(
        _ url: URL,
        priority: TaskPriority = Task.currentPriority,
        memoryBudget: PresentationMemoryBudget = .shared,
        memoryPolicy: VideoPreparationMemoryPolicy = .standard
    ) async throws -> VideoWarmMetadata {
        let snapshot = try await VideoSourcePreparation.load(
            url,
            priority: priority,
            memoryBudget: memoryBudget,
            memoryPolicy: memoryPolicy
        )
        return VideoWarmMetadata(
            url: snapshot.url,
            sourceFingerprint: snapshot.sourceFingerprint,
            pixelSize: snapshot.pixelSize,
            duration: snapshot.duration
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
        let snapshot = try await VideoSourcePreparation.load(
            url,
            priority: priority,
            memoryBudget: memoryBudget,
            memoryPolicy: memoryPolicy
        )
        return VideoPreparedSource(
            url: snapshot.url,
            asset: snapshot.asset,
            sourceFingerprint: snapshot.sourceFingerprint,
            pixelSize: snapshot.pixelSize,
            duration: snapshot.duration
        )
    }
}

struct VideoSourceSnapshot: @unchecked Sendable {
    let url: URL
    let asset: AVURLAsset
    let sourceFingerprint: String
    let pixelSize: CGSize
    let duration: TimeInterval
}

enum VideoSourcePreparation {
    static func load(
        _ url: URL,
        priority: TaskPriority,
        memoryBudget: PresentationMemoryBudget,
        memoryPolicy: VideoPreparationMemoryPolicy
    ) async throws -> VideoSourceSnapshot {
        try await memoryBudget.withReservation(
            cost: memoryPolicy.reservedWorkingBytes,
            priority: .init(taskPriority: priority)
        ) {
            try await loadWithinReservation(url)
        }
    }

    /// Callers that already reserved `VideoPreparationMemoryPolicy` use the
    /// same stable source owner without nesting another process reservation.
    static func loadWithinReservation(_ url: URL) async throws -> VideoSourceSnapshot {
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
            return VideoSourceSnapshot(
                url: url,
                asset: asset,
                sourceFingerprint: fingerprint,
                pixelSize: pixelSize,
                duration: duration
            )
        }
    }
}
