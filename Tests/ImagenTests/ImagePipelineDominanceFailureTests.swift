import CoreGraphics
import Foundation
@testable import Imagen
import Testing

struct ImagePipelineDominanceFailureTests {
    @Test func retriesTheExactSmallerBudgetWhenADominatingFlightFails() async throws {
        let probe = BudgetSensitiveDecodeProbe(failingAbove: 2048)
        let pipeline = ImagePipeline(decoders: [BudgetSensitiveDecoder(probe: probe)])
        let asset = ImageAsset(url: URL(fileURLWithPath: "/tmp/budget-sensitive.raw"))

        let large = Task {
            try await pipeline.decode(asset, frameIndex: 0, maxPixelSize: 4096)
        }
        await probe.waitUntilFailingDecodeStarts()
        let small = Task {
            try await pipeline.decode(asset, frameIndex: 0, maxPixelSize: 160)
        }
        try await Task.sleep(for: .milliseconds(20))
        #expect(await probe.requestedSizes == [4096])

        await probe.releaseFailingDecode()
        await #expect(throws: ImageDecodingError.renderingFailed) {
            try await large.value
        }
        let decoded = try await small.value

        #expect(decoded.formatName == "TEST")
        #expect(await probe.requestedSizes == [4096, 160])
    }

    @Test func degradedFallbackCacheNeverErasesRicherSmallBudgetSemantics() async throws {
        let probe = FallbackSemanticsProbe(blocksLargePrimary: false)
        let pipeline = ImagePipeline(decoders: [
            RichBudgetDecoder(probe: probe),
            FlatFallbackDecoder(probe: probe),
        ])
        let asset = ImageAsset(url: URL(fileURLWithPath: "/tmp/fallback-cache.raw"))

        let degraded = try await pipeline.decode(asset, frameIndex: 0, maxPixelSize: 4096)
        let rich = try await pipeline.decode(asset, frameIndex: 0, maxPixelSize: 160)

        #expect(degraded.frameCount == 1)
        #expect(rich.frameCount == 3)
        #expect(probe.calls == ["primary:4096", "fallback:4096", "primary:160"])
    }

    @Test func degradedDominatingFlightRetriesTheExactSmallBudget() async throws {
        let probe = FallbackSemanticsProbe(blocksLargePrimary: true)
        let pipeline = ImagePipeline(decoders: [
            RichBudgetDecoder(probe: probe),
            FlatFallbackDecoder(probe: probe),
        ])
        let asset = ImageAsset(url: URL(fileURLWithPath: "/tmp/fallback-flight.raw"))

        let large = Task {
            try await pipeline.decode(asset, frameIndex: 0, maxPixelSize: 4096)
        }
        #expect(probe.waitUntilLargePrimaryStarts())
        let small = Task {
            try await pipeline.decode(asset, frameIndex: 0, maxPixelSize: 160)
        }
        try await Task.sleep(for: .milliseconds(20))
        probe.releaseLargePrimary()

        #expect(try await large.value.frameCount == 1)
        #expect(try await small.value.frameCount == 3)
        #expect(probe.calls.count(where: { $0 == "primary:160" }) == 1)
    }
}

private actor BudgetSensitiveDecodeProbe {
    private let failingAbove: Int
    private(set) var requestedSizes: [Int] = []
    private var failingDecodeStarted = false
    private var isReleased = false
    private var startContinuations: [CheckedContinuation<Void, Never>] = []
    private var releaseContinuations: [CheckedContinuation<Void, Never>] = []

    init(failingAbove: Int) {
        self.failingAbove = failingAbove
    }

    func run(maxPixelSize: Int) async throws {
        requestedSizes.append(maxPixelSize)
        guard maxPixelSize > failingAbove else { return }

        failingDecodeStarted = true
        startContinuations.forEach { $0.resume() }
        startContinuations.removeAll()
        if !isReleased {
            await withCheckedContinuation { continuation in
                releaseContinuations.append(continuation)
            }
        }
        throw ImageDecodingError.renderingFailed
    }

    func waitUntilFailingDecodeStarts() async {
        guard !failingDecodeStarted else { return }
        await withCheckedContinuation { continuation in
            startContinuations.append(continuation)
        }
    }

    func releaseFailingDecode() {
        isReleased = true
        releaseContinuations.forEach { $0.resume() }
        releaseContinuations.removeAll()
    }
}

private struct BudgetSensitiveDecoder: ImageDecoder {
    let probe: BudgetSensitiveDecodeProbe

    func decode(_: URL, frameIndex: Int, maxPixelSize: Int) async throws -> DecodedImage {
        try await probe.run(maxPixelSize: maxPixelSize)
        let context = CGContext(
            data: nil,
            width: 2,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        return DecodedImage(
            image: context.makeImage()!,
            sourceGeometry: .pixels(CGSize(width: 2, height: 1)),
            formatName: "TEST",
            frameIndex: frameIndex,
            frameCount: 1,
            frameDuration: nil
        )
    }
}

private final class FallbackSemanticsProbe: @unchecked Sendable {
    private let blocksLargePrimary: Bool
    private let lock = NSLock()
    private let largePrimaryStarted = DispatchSemaphore(value: 0)
    private let largePrimaryRelease = DispatchSemaphore(value: 0)
    private var recordedCalls: [String] = []

    init(blocksLargePrimary: Bool) {
        self.blocksLargePrimary = blocksLargePrimary
    }

    var calls: [String] {
        lock.withLock { recordedCalls }
    }

    func runPrimary(maxPixelSize: Int) throws {
        lock.withLock { recordedCalls.append("primary:\(maxPixelSize)") }
        guard maxPixelSize > 2048 else { return }
        if blocksLargePrimary {
            largePrimaryStarted.signal()
            largePrimaryRelease.wait()
        }
        throw ImageDecodingError.renderingFailed
    }

    func recordFallback(maxPixelSize: Int) {
        lock.withLock { recordedCalls.append("fallback:\(maxPixelSize)") }
    }

    func waitUntilLargePrimaryStarts() -> Bool {
        largePrimaryStarted.wait(timeout: .now() + 1) == .success
    }

    func releaseLargePrimary() {
        largePrimaryRelease.signal()
    }
}

private struct RichBudgetDecoder: ImageDecoder {
    let probe: FallbackSemanticsProbe

    func decode(_: URL, frameIndex: Int, maxPixelSize: Int) async throws -> DecodedImage {
        try probe.runPrimary(maxPixelSize: maxPixelSize)
        return try makeSemanticDecodedImage(
            formatName: "RICH",
            frameIndex: frameIndex,
            frameCount: 3
        )
    }
}

private struct FlatFallbackDecoder: ImageDecoder {
    let probe: FallbackSemanticsProbe

    func decode(_: URL, frameIndex: Int, maxPixelSize: Int) async throws -> DecodedImage {
        probe.recordFallback(maxPixelSize: maxPixelSize)
        return try makeSemanticDecodedImage(
            formatName: "FLAT",
            frameIndex: frameIndex,
            frameCount: 1
        )
    }
}

private func makeSemanticDecodedImage(
    formatName: String,
    frameIndex: Int,
    frameCount: Int
) throws -> DecodedImage {
    guard let context = CGContext(
        data: nil,
        width: 2,
        height: 1,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ), let image = context.makeImage() else {
        throw ImageDecodingError.renderingFailed
    }
    return DecodedImage(
        image: image,
        sourceGeometry: .pixels(CGSize(width: 2, height: 1)),
        formatName: formatName,
        frameIndex: frameIndex,
        frameCount: frameCount,
        frameDuration: nil
    )
}
