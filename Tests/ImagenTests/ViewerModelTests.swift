import CoreGraphics
import Foundation
@testable import Imagen
import Testing

struct ViewerModelTests {
    @MainActor
    @Test func singleToggleHidesAndRestoresChrome() {
        let viewer = ViewerModel()

        viewer.toggleChromeVisibility()
        #expect(!viewer.showsDetails)

        viewer.toggleChromeVisibility()
        #expect(viewer.showsDetails)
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
}

private extension ViewerModel {
    var isReady: Bool {
        if case .ready = state {
            true
        } else {
            false
        }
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

private struct ViewerTestDecoder: ImageDecoder {
    let name = "viewer-test"

    func canDecode(_: URL) -> Bool {
        true
    }

    func decode(_: URL, maxPixelSize _: Int) async throws -> DecodedImage {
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
            sourcePixelSize: CGSize(width: 2, height: 1),
            formatName: "TEST",
            frameCount: 1,
            colorProfile: nil,
            decoderName: name
        )
    }
}
