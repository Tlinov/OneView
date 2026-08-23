import AppKit
import Foundation
@testable import OneView
import Testing

struct PreviewTestFixture {
    let url: URL

    init(plan: PresentationPlan) throws {
        let pathExtension = switch plan {
        case .raster: "gif"
        case .pdf: "pdf"
        case .svg: "svg"
        case .video: "mov"
        case .text: "md"
        case .systemPreview: "oneview-test"
        }
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-preview-\(UUID().uuidString)")
            .appendingPathExtension(pathExtension)
        try Data([0]).write(to: url)
    }

    func remove() {
        try? FileManager.default.removeItem(at: url)
    }
}

actor ControlledPassivePreviewRenderer: PassivePreviewRendering {
    private(set) var startCount = 0
    private(set) var cancellationCount = 0
    private var released = false
    private var cancelled: Set<UUID> = []
    private var continuations: [UUID: CheckedContinuation<Void, Never>] = [:]

    func render(_ request: PassivePreviewRequest) async throws -> PassivePreviewArtifact {
        startCount += 1
        let id = UUID()
        await withTaskCancellationHandler {
            await waitForRelease(id)
        } onCancel: {
            Task { await self.cancel(id) }
        }
        try Task.checkCancellation()
        return try makePassiveArtifact(byte: 0x7F, request: request)
    }

    func releaseAll() {
        released = true
        let waiting = continuations.values
        continuations.removeAll()
        waiting.forEach { $0.resume() }
    }

    private func waitForRelease(_ id: UUID) async {
        guard !released, cancelled.remove(id) == nil else { return }
        await withCheckedContinuation { continuation in
            continuations[id] = continuation
        }
    }

    private func cancel(_ id: UUID) {
        cancellationCount += 1
        if let continuation = continuations.removeValue(forKey: id) {
            continuation.resume()
        } else {
            cancelled.insert(id)
        }
    }
}

actor CountingPassivePreviewRenderer: PassivePreviewRendering {
    private(set) var startCount = 0

    func render(_ request: PassivePreviewRequest) async throws -> PassivePreviewArtifact {
        startCount += 1
        return try makePassiveArtifact(byte: 0x55, request: request)
    }
}

actor FailingPassivePreviewRenderer: PassivePreviewRendering {
    private(set) var startCount = 0

    func render(_: PassivePreviewRequest) async throws -> PassivePreviewArtifact {
        startCount += 1
        throw PreviewTestError.renderingFailed
    }
}

actor FileBackedPassivePreviewRenderer: PassivePreviewRendering {
    private(set) var startCount = 0

    func render(_ request: PassivePreviewRequest) async throws -> PassivePreviewArtifact {
        startCount += 1
        let byte = try Data(contentsOf: request.url).first ?? 0
        return try makePassiveArtifact(byte: byte, request: request)
    }
}

actor RecordingVideoPosterRenderer: PassiveVideoPosterRendering {
    private(set) var requestCount = 0

    func renderPoster(
        _ request: OneViewPassivePreviewRequest
    ) async throws -> PassiveVideoPoster {
        requestCount += 1
        let image = try makePreviewImage(byte: 0xA5)
        return PassiveVideoPoster(
            image: image,
            sourceSize: CGSize(width: image.width, height: image.height),
            formatName: request.fileURL.pathExtension.uppercased()
        )
    }
}

actor AnimatedRasterPreviewDecoder: RasterDecoder {
    private(set) var requestedFrames: [Int] = []

    func decode(
        _ url: URL,
        frameIndex: Int,
        maxPixelSize: Int
    ) async throws -> RasterDecode {
        try await decode(RasterDecodeRequest(
            url: url,
            frameIndex: frameIndex,
            maxPixelSize: maxPixelSize,
            priority: Task.currentPriority
        ))
    }

    func decode(_ request: RasterDecodeRequest) async throws -> RasterDecode {
        requestedFrames.append(request.frameIndex)
        let image = try makePreviewImage(byte: UInt8(request.frameIndex))
        return RasterDecode(
            image: image,
            sourceGeometry: .pixels(CGSize(width: image.width, height: image.height)),
            formatName: "ANIMATED TEST",
            frameIndex: request.frameIndex,
            frameCount: 3,
            frameDuration: 0.02,
            temporalModel: .animation(RasterFrameTimeline(count: 3))
        )
    }
}

enum PreviewTestError: Error {
    case renderingFailed
    case imageCreationFailed
    case timedOut
}

private func makePassiveArtifact(
    byte: UInt8,
    request: PassivePreviewRequest
) throws -> PassivePreviewArtifact {
    let image = try makePreviewImage(byte: byte)
    return PassivePreviewArtifact(
        image: image,
        sourceGeometry: .pixels(CGSize(width: image.width, height: image.height)),
        formatName: "TEST",
        itemIndex: request.itemIndex,
        itemCount: 1
    )
}

private func makePreviewImage(byte: UInt8) throws -> CGImage {
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard let context = CGContext(
        data: nil,
        width: 16,
        height: 16,
        bitsPerComponent: 8,
        bytesPerRow: 16 * 4,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { throw PreviewTestError.imageCreationFailed }
    let component = CGFloat(byte) / 255
    context.setFillColor(red: component, green: 0.25, blue: 0.75, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
    guard let image = context.makeImage() else {
        throw PreviewTestError.imageCreationFailed
    }
    return image
}

extension CGImage {
    var byteCount: Int {
        bytesPerRow * height
    }
}
