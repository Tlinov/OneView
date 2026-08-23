import CoreGraphics
import Foundation
@testable import OneView
import Testing

struct QuickLookPreviewRendererTests {
    @Test func boundsSystemFallbackLatencyEvenWhenTheGeneratorIgnoresCancellation() async {
        let block: @Sendable () -> Void = {
            Thread.sleep(forTimeInterval: 0.2)
        }
        let decoder = QuickLookPreviewRenderer(responseTimeout: .milliseconds(5)) { _, _ in
            block()
            throw PresentationPreparationError.renderingFailed
        }
        let clock = ContinuousClock()
        let started = clock.now

        await #expect(throws: PresentationPreparationError.timedOut) {
            _ = try await decoder.render(
                URL(fileURLWithPath: "/tmp/slow.psd"),
                itemIndex: 0,
                maxPixelSize: 2048
            )
        }
        #expect(started.duration(to: clock.now) < .milliseconds(100))
    }

    @Test func usesRendererOutputAsInferredPreviewGeometry() async throws {
        let decoder = QuickLookPreviewRenderer(responseTimeout: .seconds(1)) { _, _ in
            makeTestImage(width: 320, height: 180)
        }

        let decoded = try await decoder.render(
            URL(fileURLWithPath: "/tmp/vector.svg"),
            itemIndex: 0,
            maxPixelSize: 2048
        )

        #expect(decoded.sourceGeometry == .inferredPoints(CGSize(width: 320, height: 180)))
    }

    @Test func normalizesOpaqueSystemErrorsBeforeTheyReachTheViewer() async {
        let decoder = QuickLookPreviewRenderer(responseTimeout: .seconds(1)) { _, _ in
            throw NSError(domain: "QLThumbnailErrorDomain", code: 0)
        }

        await #expect(throws: PresentationPreparationError.renderingFailed) {
            _ = try await decoder.render(
                URL(fileURLWithPath: "/tmp/system-fallback.psd"),
                itemIndex: 0,
                maxPixelSize: 2048
            )
        }
    }
}

private func makeTestImage(width: Int, height: Int) -> CGImage {
    let context = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    return context.makeImage()!
}
