import AppKit
import CoreGraphics
import Foundation
@testable import OneView
import Testing

struct OneViewContentControllerLifecycleTests {
    @MainActor
    @Test func hotFailureKeepsCommittedIntentAndExactSurface() async throws {
        let first = ImageAsset(url: URL(fileURLWithPath: "/tmp/embedded-first.png"))
        let second = ImageAsset(url: URL(fileURLWithPath: "/tmp/embedded-second.png"))
        let gate = ContentCandidateGate()
        let factory = PresentationCandidateFactory(buildOverride: { asset, _ in
            let presentation = try rasterPresentation()
            if asset.url == first.url {
                return PresentationCandidate(prepared: asset, presentation: presentation)
            }
            return PresentationCandidate(
                asset: asset,
                presentation: presentation,
                preparation: {
                    try await gate.wait()
                    throw PresentationPreparationError.renderingFailed
                }
            )
        })
        let controller = OneViewContentController(
            fileURL: first.url,
            mode: .read,
            candidateFactory: factory
        )
        _ = controller.view
        defer { controller.suspend() }
        try await waitUntil { controller.state == .ready(first.url) }

        controller.setFileURL(second.url)
        try await waitUntil { await gate.hasStarted }

        #expect(controller.fileURL == first.url)
        #expect(controller.mode == .read)
        #expect(findSubview(CanvasImageView.self, in: controller.view) != nil)
        #expect(findSubview(NSProgressIndicator.self, in: controller.view) == nil)

        await gate.release()
        try await waitUntil {
            if case let .failed(url, _) = controller.state { return url == second.url }
            return false
        }

        #expect(controller.fileURL == first.url)
        #expect(controller.mode == .read)
        #expect(findSubview(CanvasImageView.self, in: controller.view) != nil)
    }

    @MainActor
    private func waitUntil(
        timeout: Duration = .seconds(2),
        _ condition: () async -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        Issue.record("Timed out waiting for embedded content state")
    }

    @MainActor
    private func findSubview<View: NSView>(
        _: View.Type,
        in root: NSView
    ) -> View? {
        if let match = root as? View { return match }
        for subview in root.subviews {
            if let match = findSubview(View.self, in: subview) { return match }
        }
        return nil
    }
}

private actor ContentCandidateGate {
    private var started = false
    private var released = false

    var hasStarted: Bool {
        started
    }

    func wait() async throws {
        started = true
        while !released {
            try Task.checkCancellation()
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    func release() {
        released = true
    }
}

@MainActor
private func rasterPresentation() throws -> PreparedPresentation {
    let context = try #require(CGContext(
        data: nil,
        width: 1,
        height: 1,
        bitsPerComponent: 8,
        bytesPerRow: 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    let image = try #require(context.makeImage())
    let decode = RasterDecode(
        image: image,
        sourceGeometry: .pixels(CGSize(width: 1, height: 1)),
        formatName: "fixture",
        frameIndex: 0,
        frameCount: 1,
        frameDuration: nil,
        temporalModel: .still
    )
    return .raster(RasterPresentation(
        decode: decode,
        playbackSession: RasterPlaybackSession(autoplay: false)
    ))
}
