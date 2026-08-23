import CoreGraphics
import Foundation
@testable import OneView

actor DecodeSequenceProbe {
    private(set) var calls: [String] = []

    func record(_ name: String) {
        calls.append(name)
    }

    func callCount(for name: String) -> Int {
        calls.count(where: { $0 == name })
    }
}

enum SequencedDecoderOutcome {
    case unsupported
    case success
}

struct SequencedDecoder: RasterDecoder {
    let name: String
    let outcome: SequencedDecoderOutcome
    let probe: DecodeSequenceProbe

    func decode(_ url: URL, frameIndex: Int, maxPixelSize: Int) async throws -> RasterDecode {
        await probe.record(name)
        switch outcome {
        case .unsupported:
            throw PresentationPreparationError.unsupported
        case .success:
            return try await SuccessfulDecoder().decode(
                url,
                frameIndex: frameIndex,
                maxPixelSize: maxPixelSize
            )
        }
    }
}

actor DecodeCounter {
    private(set) var value = 0

    func record() async throws {
        value += 1
        try await Task.sleep(for: .milliseconds(20))
    }
}

struct CountingDecoder: RasterDecoder {
    let counter: DecodeCounter

    func decode(_ url: URL, frameIndex: Int, maxPixelSize: Int) async throws -> RasterDecode {
        try await counter.record()
        return try await SuccessfulDecoder().decode(
            url,
            frameIndex: frameIndex,
            maxPixelSize: maxPixelSize
        )
    }
}

struct SuccessfulDecoder: RasterDecoder {
    func decode(_: URL, frameIndex: Int, maxPixelSize _: Int) async throws -> RasterDecode {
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

actor CancellableDecodeProbe {
    private(set) var startCount = 0
    private(set) var wasCancelled = false
    private var isReleased = false
    private var startContinuations: [CheckedContinuation<Void, Never>] = []
    private var releaseContinuations: [CheckedContinuation<Void, Never>] = []

    func run() async throws {
        startCount += 1
        startContinuations.forEach { $0.resume() }
        startContinuations.removeAll()
        await withTaskCancellationHandler {
            await waitUntilReleased()
        } onCancel: {
            Task { await self.recordCancellation() }
        }
        try Task.checkCancellation()
    }

    func waitUntilStarted() async {
        guard startCount == 0 else { return }
        await withCheckedContinuation { continuation in
            startContinuations.append(continuation)
        }
    }

    func release() {
        isReleased = true
        releaseContinuations.forEach { $0.resume() }
        releaseContinuations.removeAll()
    }

    private func waitUntilReleased() async {
        guard !isReleased else { return }
        await withCheckedContinuation { continuation in
            releaseContinuations.append(continuation)
        }
    }

    private func recordCancellation() {
        wasCancelled = true
    }
}

struct CancellableDecoder: RasterDecoder {
    let probe: CancellableDecodeProbe

    func decode(_ url: URL, frameIndex: Int, maxPixelSize: Int) async throws -> RasterDecode {
        try await probe.run()
        return try await SuccessfulDecoder().decode(
            url,
            frameIndex: frameIndex,
            maxPixelSize: maxPixelSize
        )
    }
}
