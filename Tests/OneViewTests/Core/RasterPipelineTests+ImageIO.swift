import CoreGraphics
import Foundation
import ImageIO
@testable import OneView
import Testing
import UniformTypeIdentifiers

extension RasterPipelineTests {
    @Test func increasingDemandStopsAtTheSourceResolution() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).png")
        defer { try? FileManager.default.removeItem(at: url) }
        try writePNG(width: 320, height: 240, to: url)
        let pipeline = RasterPipeline()
        let asset = ImageAsset(url: url)
        let preview = try await pipeline.decode(asset, frameIndex: 0, maxPixelSize: 64)
        let original = try await pipeline.decode(asset, frameIndex: 0, maxPixelSize: 320)
        let detail = try await pipeline.decode(asset, frameIndex: 0, maxPixelSize: 4096)
        #expect(preview.image.width == 64)
        #expect(original.image.width == 320)
        #expect(original.image.height == 240)
        #expect(detail.image === original.image)
        #expect(await pipeline.cache.count == 2)
        try writePNG(width: 640, height: 480, to: url)
        let replacement = try await pipeline.decode(asset, frameIndex: 0, maxPixelSize: 4096)
        #expect(replacement.image.width == 640)
        #expect(replacement.image.height == 480)
    }

    @Test func increasingDemandStopsAtTheDecodersMemoryLimitAndResumesAfterEviction() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).png")
        defer { try? FileManager.default.removeItem(at: url) }
        try writePNG(width: 320, height: 240, to: url)
        let budget = PresentationMemoryBudget(maximumRetainedBytes: 1024 * 1024, maximumTransientBytes: 1024 * 1024)
        let pipeline = RasterPipeline(
            decoder: ImageIORasterDecoder(
                memoryBudget: budget,
                workingSetPolicy: RasterWorkingSetPolicy(maximumWorkingBytes: 96 * 72 * 8)
            ),
            resourceBudget: budget
        )
        let asset = ImageAsset(url: url)
        let partial = try await pipeline.decode(asset, frameIndex: 0, maxPixelSize: 48)
        let limited = try await pipeline.decode(asset, frameIndex: 0, maxPixelSize: 128)
        let detail = try await pipeline.decode(asset, frameIndex: 0, maxPixelSize: 4096)
        #expect(partial.image.width == 48)
        #expect(limited.image.width == 96)
        #expect(limited.image.height == 72)
        #expect(detail.image === limited.image)
        await budget.handleMemoryPressure()
        let refreshed = try await pipeline.decode(asset, frameIndex: 0, maxPixelSize: 4096)
        #expect(refreshed.image !== limited.image)
        #expect(refreshed.image.width == 96)
    }

    @Test func sourceReplacementReplansBeforeDecodingTheNewRaster() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-raster-replan-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("source.png")
        let replacement = directory.appendingPathComponent("replacement.png")
        try writePNG(width: 16, height: 16, to: url)
        try writePNG(width: 1024, height: 768, to: replacement)

        let maximumTransientBytes = 64 * 1024 * 1024
        let budget = PresentationMemoryBudget(
            maximumRetainedBytes: 16 * 1024 * 1024,
            maximumTransientBytes: maximumTransientBytes
        )
        let blocker = ReservationBlocker()
        let heldReservation = Task {
            try await budget.withReservation(
                cost: maximumTransientBytes,
                priority: .visible
            ) {
                await blocker.hold()
            }
        }
        await blocker.waitUntilHeld()

        let pipeline = RasterPipeline(
            decoder: ImageIORasterDecoder(memoryBudget: budget),
            resourceBudget: budget
        )
        let decode = Task {
            try await pipeline.decode(
                ImageAsset(url: url),
                frameIndex: 0,
                maxPixelSize: 2048
            )
        }
        try await waitUntil { await budget.snapshot().waitingReservations == 1 }
        _ = try FileManager.default.replaceItemAt(url, withItemAt: replacement)

        await blocker.release()
        try await heldReservation.value
        let result = try await decode.value

        #expect(result.sourceGeometry == .pixels(CGSize(width: 1024, height: 768)))
        #expect(result.image.width == 1024)
        #expect(result.image.height == 768)
        #expect(await budget.snapshot().reservedBytes == 0)
    }

    private func writePNG(width: Int, height: Int, to url: URL) throws {
        let context = try #require(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(red: 0.15, green: 0.35, blue: 0.75, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let destination = try #require(CGImageDestinationCreateWithURL(
            url as CFURL,
            UTType.png.identifier as CFString,
            1,
            nil
        ))
        try CGImageDestinationAddImage(destination, #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(destination))
    }
}

private actor ReservationBlocker {
    private var held = false
    private var released = false
    private var heldContinuations: [CheckedContinuation<Void, Never>] = []
    private var releaseContinuations: [CheckedContinuation<Void, Never>] = []

    func hold() async {
        held = true
        heldContinuations.forEach { $0.resume() }
        heldContinuations.removeAll()
        guard !released else { return }
        await withCheckedContinuation { continuation in
            releaseContinuations.append(continuation)
        }
    }

    func waitUntilHeld() async {
        guard !held else { return }
        await withCheckedContinuation { continuation in
            heldContinuations.append(continuation)
        }
    }

    func release() {
        released = true
        releaseContinuations.forEach { $0.resume() }
        releaseContinuations.removeAll()
    }
}
