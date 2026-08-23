import CoreGraphics
import Foundation
@testable import OneView
import Testing

struct RasterPipelineDominanceFailureTests {
    @Test func retriesTheExactSmallerBudgetWhenADominatingFlightFails() async throws {
        let probe = BudgetSensitiveDecodeProbe(failingAbove: 2048)
        let pipeline = RasterPipeline(decoder: BudgetSensitiveDecoder(probe: probe))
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
        await #expect(throws: PresentationPreparationError.renderingFailed) {
            try await large.value
        }
        let decoded = try await small.value

        #expect(decoded.formatName == "TEST")
        #expect(await probe.requestedSizes == [4096, 160])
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
        throw PresentationPreparationError.renderingFailed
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

private struct BudgetSensitiveDecoder: RasterDecoder {
    let probe: BudgetSensitiveDecodeProbe

    func decode(_: URL, frameIndex: Int, maxPixelSize: Int) async throws -> RasterDecode {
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
        return RasterDecode(
            image: context.makeImage()!,
            sourceGeometry: .pixels(CGSize(width: 2, height: 1)),
            formatName: "TEST",
            frameIndex: frameIndex,
            frameCount: 1,
            frameDuration: nil,
            temporalModel: .still
        )
    }
}
