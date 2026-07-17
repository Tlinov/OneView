import CoreGraphics
import Foundation
@testable import Imagen
import Testing

struct ViewerModelTests {
    @MainActor
    @Test func singleToggleHidesAndRestoresChrome() {
        let viewer = ViewerModel()

        viewer.toggleChrome()
        #expect(!viewer.showsChrome)

        viewer.toggleChrome()
        #expect(viewer.showsChrome)
    }

    @MainActor
    @Test func selectedImageLoadsWithoutWaitingForFolderDiscovery() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let selectedURL = directory.appendingPathComponent("selected.png")
        FileManager.default.createFile(atPath: selectedURL.path, contents: Data())
        let discovery = ControlledCatalogDiscovery()
        let viewer = ViewerModel(
            pipeline: ImagePipeline(decoders: [ViewerTestDecoder()]),
            catalogDiscovery: discovery
        )

        viewer.open(selectedURL)

        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(1))
        while !viewer.isReady, clock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }

        #expect(viewer.isReady)
        await discovery.release()
    }

    @MainActor
    @Test func navigatesEveryPageWithoutChangingTheSelectedFile() async throws {
        let viewer = ViewerModel(
            pipeline: ImagePipeline(decoders: [ViewerTestDecoder(frameCount: 3)])
        )
        viewer.open(URL(fileURLWithPath: "/tmp/document.pdf"))
        try await waitUntil { viewer.isReady }

        viewer.showNextFrame()
        try await waitUntil { viewer.readyFrameIndex == 1 }

        #expect(viewer.frameIndex == 1)
        #expect(viewer.frameCount == 3)
        #expect(viewer.canShowPreviousFrame)
        #expect(viewer.canShowNextFrame)
    }

    @MainActor
    @Test func animatedMediaAdvancesAndCanBePaused() async throws {
        let viewer = ViewerModel(
            pipeline: ImagePipeline(decoders: [ViewerTestDecoder(frameCount: 2, frameDuration: 0.05)])
        )
        viewer.open(URL(fileURLWithPath: "/tmp/animation.gif"))

        try await waitUntil { viewer.frameIndex == 1 }
        viewer.toggleAnimationPlayback()
        let pausedFrame = viewer.frameIndex
        try await Task.sleep(for: .milliseconds(80))

        #expect(!viewer.isAnimationPlaying)
        #expect(viewer.frameIndex == pausedFrame)
    }

    @MainActor
    @Test func higherRenderDemandReloadsTheCurrentFrameOnce() async throws {
        let requests = DecodeRequests()
        let viewer = ViewerModel(
            pipeline: ImagePipeline(decoders: [
                ViewerTestDecoder(
                    sourcePixelSize: CGSize(width: 12000, height: 8000),
                    requests: requests
                ),
            ])
        )
        viewer.open(URL(fileURLWithPath: "/tmp/huge.tiff"))
        try await waitUntil { viewer.isReady }

        viewer.requestRender(maxPixelSize: 4096)
        try await waitUntil { await requests.contains(maxPixelSize: 4096) }

        #expect(await requests.count(maxPixelSize: 4096) == 1)
    }

    @MainActor
    @Test func aNewAssetStartsAtViewportResolutionInsteadOfInheritedDetailZoom() async throws {
        let requests = DecodeRequests()
        let viewer = ViewerModel(
            pipeline: ImagePipeline(decoders: [
                ViewerTestDecoder(
                    sourcePixelSize: CGSize(width: 12000, height: 8000),
                    requests: requests
                ),
            ])
        )
        viewer.updateRenderViewport(size: CGSize(width: 1512, height: 982), backingScale: 2)
        viewer.open(URL(fileURLWithPath: "/tmp/first.tiff"))
        try await waitUntil { await requests.count(maxPixelSize: 3072) == 1 }

        viewer.requestRender(maxPixelSize: 8192)
        try await waitUntil { await requests.count(maxPixelSize: 8192) == 1 }
        viewer.open(URL(fileURLWithPath: "/tmp/second.tiff"))
        try await waitUntil { await requests.count(maxPixelSize: 3072) == 2 }

        #expect(await requests.count(maxPixelSize: 8192) == 1)
    }

    @MainActor
    private func waitUntil(
        timeout: Duration = .seconds(1),
        _ condition: @escaping @MainActor () async -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while await !condition(), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(await condition())
    }
}

private extension ViewerModel {
    var isReady: Bool {
        if case .ready = state {
            true
        } else {
            false
        }
    }

    var readyFrameIndex: Int? {
        guard case let .ready(_, decoded) = state else { return nil }
        return decoded.frameIndex
    }
}

private actor ControlledCatalogDiscovery: FolderCatalogDiscovering {
    private var isReleased = false
    private var continuations: [CheckedContinuation<Void, Never>] = []

    func discover(containing selectedURL: URL) async -> FolderCatalog {
        await waitUntilReleased()
        return FolderCatalog(containing: selectedURL)
    }

    func release() {
        isReleased = true
        continuations.forEach { $0.resume() }
        continuations.removeAll()
    }

    private func waitUntilReleased() async {
        guard !isReleased else { return }
        await withCheckedContinuation { continuation in
            if isReleased {
                continuation.resume()
            } else {
                continuations.append(continuation)
            }
        }
    }
}

private actor DecodeRequests {
    private var maxPixelSizes: [Int] = []

    func record(maxPixelSize: Int) {
        maxPixelSizes.append(maxPixelSize)
    }

    func contains(maxPixelSize: Int) -> Bool {
        maxPixelSizes.contains(maxPixelSize)
    }

    func count(maxPixelSize: Int) -> Int {
        maxPixelSizes.count(where: { $0 == maxPixelSize })
    }
}

private struct ViewerTestDecoder: ImageDecoder {
    var frameCount = 1
    var frameDuration: TimeInterval?
    var sourcePixelSize = CGSize(width: 2, height: 1)
    var requests: DecodeRequests?

    func canDecode(_: URL) -> Bool {
        true
    }

    func decode(_: URL, frameIndex: Int, maxPixelSize: Int) async throws -> DecodedImage {
        await requests?.record(maxPixelSize: maxPixelSize)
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
            sourcePixelSize: sourcePixelSize,
            formatName: "TEST",
            frameIndex: frameIndex,
            frameCount: frameCount,
            frameDuration: frameDuration
        )
    }
}
