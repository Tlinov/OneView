import CoreGraphics
import Foundation
@testable import OneView
@testable import OneViewApplication
import OneViewTestSupport
import Testing

extension ViewerModel {
    var isReady: Bool {
        if case .presented(_, .raster) = state {
            true
        } else {
            false
        }
    }

    var readyFrameIndex: Int? {
        guard case let .presented(_, .raster(raster)) = state else { return nil }
        return raster.frame.index
    }

    var readyAssetID: URL? {
        guard case let .presented(asset, .raster(_)) = state else { return nil }
        return asset.id
    }

    var textDocument: EditableTextDocument? {
        guard case let .presented(_, .text(presentation)) = state else { return nil }
        return presentation.document
    }
}

actor ControlledCatalogDiscovery: FolderCatalogDiscovering {
    private var isReleased = false
    private var continuations: [CheckedContinuation<Void, Never>] = []

    func discover(
        containing selectedURL: URL,
        behavior _: ViewerBehaviorSnapshot
    ) async -> FolderCatalog {
        await waitUntilReleased()
        return FolderCatalog(
            selectedURL: selectedURL,
            candidates: FolderCatalog.candidates(containing: selectedURL) ?? [],
            mode: .allSupported,
            assignedExtensions: []
        )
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

actor DecodeRequests {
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

    var totalCount: Int {
        maxPixelSizes.count
    }
}

actor DecodeGate {
    private let blockedURL: URL
    private var isReleased = false
    private var continuations: [CheckedContinuation<Void, Never>] = []

    init(blockedURL: URL) {
        self.blockedURL = blockedURL
    }

    func waitIfNeeded(for url: URL) async {
        guard url == blockedURL, !isReleased else { return }
        await withCheckedContinuation { continuation in
            continuations.append(continuation)
        }
    }

    func release() {
        isReleased = true
        continuations.forEach { $0.resume() }
        continuations.removeAll()
    }
}

struct ViewerTestDecoder: RasterDecoder {
    var frameCount = 1
    var frameDuration: TimeInterval?
    var sourcePixelSize = CGSize(width: 2, height: 1)
    var effectiveMaxPixelSize: Int?
    var requests: DecodeRequests?
    var decodeGate: DecodeGate?

    func decode(_ url: URL, frameIndex: Int, maxPixelSize: Int) async throws -> RasterDecode {
        await decodeGate?.waitIfNeeded(for: url)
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
        return RasterDecode(
            image: context.makeImage()!,
            sourceGeometry: .pixels(sourcePixelSize),
            formatName: "TEST",
            frameIndex: frameIndex,
            frameCount: frameCount,
            frameDuration: frameDuration,
            temporalModel: frameDuration == nil
                ? (frameCount == 1 ? .still : .pages(count: frameCount))
                : .animation(RasterFrameTimeline(count: frameCount)),
            effectiveMaxPixelSize: effectiveMaxPixelSize
        )
    }
}

enum ViewerTextWriterError: Error {
    case failed
}
