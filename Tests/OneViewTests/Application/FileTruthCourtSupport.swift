import CoreGraphics
import Foundation
@testable import OneView
@testable import OneViewApplication

struct FileTruthFixture {
    let viewer: ViewerModel
    let firstURL: URL
    let secondURL: URL
}

struct FileTruthRequest: Hashable {
    let name: String
    let occurrence: Int
}

@MainActor
final class FileTruthRecorder {
    private let image: CGImage
    private let preparationGates: [FileTruthRequest: FileTruthGate]
    private let discardGates: [FileTruthRequest: FileTruthGate]
    private var occurrences: [String: Int] = [:]
    private(set) var requests: [FileTruthRequest] = []
    private(set) var retirementStarted: [FileTruthRequest] = []
    private(set) var playbackSessions: [FileTruthRequest: RasterPlaybackSession] = [:]

    init(
        image: CGImage,
        preparationGates: [FileTruthRequest: FileTruthGate] = [:],
        discardGates: [FileTruthRequest: FileTruthGate] = [:]
    ) {
        self.image = image
        self.preparationGates = preparationGates
        self.discardGates = discardGates
    }

    lazy var factory = PresentationCandidateFactory(buildOverride: { [unowned self] asset, _ in
        let occurrence = (occurrences[asset.name] ?? 0) + 1
        occurrences[asset.name] = occurrence
        let request = FileTruthRequest(name: asset.name, occurrence: occurrence)
        requests.append(request)

        let decode = RasterDecode(
            image: image,
            sourceGeometry: .pixels(CGSize(width: 1, height: 1)),
            formatName: "FILE_TRUTH",
            frameIndex: 0,
            frameCount: 1,
            frameDuration: nil,
            temporalModel: .still
        )
        let playback = RasterPlaybackSession(autoplay: false)
        playback.accept(decode.frame)
        playbackSessions[request] = playback
        let presentation = PreparedPresentation.raster(RasterPresentation(
            decode: decode,
            playbackSession: playback
        ))
        return PresentationCandidate(
            asset: asset,
            presentation: presentation,
            preparation: { [preparationGates] in
                try await preparationGates[request]?.wait()
            },
            discard: { [weak self, discardGates] in
                self?.retirementStarted.append(request)
                try? await discardGates[request]?.wait()
                presentation.invalidate()
            }
        )
    })

    func requestCount(named name: String) -> Int {
        requests.count { $0.name == name }
    }
}

@MainActor
final class FileTruthGate {
    private enum Resolution {
        case success
        case failure
        case cancelled
    }

    private var resolution: Resolution?
    private var waiter: (UUID, CheckedContinuation<Void, Error>)?

    var hasWaiter: Bool {
        waiter != nil
    }

    func wait() async throws {
        if let resolution { return try resolve(resolution) }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if let resolution {
                    do {
                        try resolve(resolution)
                        continuation.resume()
                    } catch {
                        continuation.resume(throwing: error)
                    }
                } else if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    waiter = (id, continuation)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancel(id: id) }
        }
    }

    func succeed() {
        finish(.success)
    }

    func fail() {
        finish(.failure)
    }

    private func cancel(id: UUID) {
        guard waiter?.0 == id else { return }
        finish(.cancelled)
    }

    private func finish(_ resolution: Resolution) {
        guard self.resolution == nil else { return }
        self.resolution = resolution
        guard let continuation = waiter?.1 else { return }
        waiter = nil
        do {
            try resolve(resolution)
            continuation.resume()
        } catch {
            continuation.resume(throwing: error)
        }
    }

    private func resolve(_ resolution: Resolution) throws {
        switch resolution {
        case .success:
            return
        case .failure:
            throw FileTruthCourtError.preparationFailed
        case .cancelled:
            throw CancellationError()
        }
    }
}

enum FileTruthCourtError: LocalizedError {
    case preparationFailed
    case timedOut

    var errorDescription: String? {
        switch self {
        case .preparationFailed: "Controlled successor failure"
        case .timedOut: "FileTruthCourt timed out"
        }
    }
}

extension ViewerModel {
    var presentedAsset: ImageAsset? {
        guard case let .presented(asset, _) = state else { return nil }
        return asset
    }

    var presentedRaster: RasterPresentation? {
        guard case let .presented(_, .raster(presentation)) = state else { return nil }
        return presentation
    }

    var isEmpty: Bool {
        if case .empty = state { true } else { false }
    }
}
