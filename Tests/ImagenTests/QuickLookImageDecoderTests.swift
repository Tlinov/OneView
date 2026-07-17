import CoreGraphics
import Foundation
@testable import Imagen
import Testing

struct QuickLookImageDecoderTests {
    @Test func boundsSystemFallbackLatencyEvenWhenTheGeneratorIgnoresCancellation() async {
        let block: @Sendable () -> Void = {
            Thread.sleep(forTimeInterval: 0.2)
        }
        let decoder = QuickLookImageDecoder(responseTimeout: .milliseconds(5)) { _, _ in
            block()
            throw ImageDecodingError.renderingFailed
        }
        let clock = ContinuousClock()
        let started = clock.now

        await #expect(throws: ImageDecodingError.timedOut) {
            _ = try await decoder.decode(
                URL(fileURLWithPath: "/tmp/slow.psd"),
                frameIndex: 0,
                maxPixelSize: 2048
            )
        }
        #expect(started.duration(to: clock.now) < .milliseconds(100))
    }
}
