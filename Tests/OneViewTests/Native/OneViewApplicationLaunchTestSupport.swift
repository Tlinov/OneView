import AppKit
import CoreGraphics
import Foundation
@testable import OneView
@testable import OneViewApplication
import OneViewTestSupport
import Testing

@MainActor
func findLaunchImageView(in view: NSView?) -> CanvasImageView? {
    guard let view else { return nil }
    if let imageView = view as? CanvasImageView { return imageView }
    return view.subviews.lazy.compactMap { findLaunchImageView(in: $0) }.first
}

@MainActor
func findLaunchSVGCanvas(in view: NSView?) -> SVGCanvasView? {
    guard let view else { return nil }
    if let canvas = view as? SVGCanvasView { return canvas }
    return view.subviews.lazy.compactMap { findLaunchSVGCanvas(in: $0) }.first
}

@MainActor
func findLaunchTextWebView(in view: NSView?) -> TextDocumentWebView? {
    guard let view else { return nil }
    if let webView = view as? TextDocumentWebView { return webView }
    return view.subviews.lazy.compactMap { findLaunchTextWebView(in: $0) }.first
}

extension ViewerModel {
    var isEmptyForLaunchTest: Bool {
        if case .empty = state { return true }
        return false
    }

    var pendingAssetURLForLaunchTest: URL? {
        pendingAsset?.url
    }

    var isReadyForLaunchTest: Bool {
        if case .presented(_, .raster) = state { return true }
        return false
    }

    var readyAssetURLForLaunchTest: URL? {
        guard case let .presented(asset, .raster(_)) = state else { return nil }
        return asset.url
    }

    var readyFormatForLaunchTest: String? {
        guard case let .presented(_, .raster(raster)) = state else { return nil }
        return raster.container.formatName
    }

    var svgAssetURLForLaunchTest: URL? {
        guard case let .presented(asset, .svg) = state else { return nil }
        return asset.url
    }

    var svgPresentationForLaunchTest: SVGPresentationController? {
        guard case let .presented(_, .svg(presentation)) = state else { return nil }
        return presentation
    }

    var launchStateDescription: String {
        switch state {
        case .empty:
            "empty; pending=\(pendingAsset?.url.path ?? "none")"
        case let .presented(asset, presentation):
            "presented \(asset.url.path); capabilities=\(presentation.capabilities)"
        case let .failed(asset, message):
            "failed \(asset.url.path): \(message)"
        }
    }

    var failedAssetURLForLaunchTest: URL? {
        guard case let .failed(asset, _) = state else { return nil }
        return asset.url
    }
}

struct LaunchRasterDecoder: RasterDecoder {
    func decode(_: URL, frameIndex: Int, maxPixelSize _: Int) async throws -> RasterDecode {
        let context = CGContext(
            data: nil,
            width: 840,
            height: 420,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(NSColor.systemPink.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 840, height: 420))
        return RasterDecode(
            image: context.makeImage()!,
            sourceGeometry: .pixels(CGSize(width: 840, height: 420)),
            formatName: "TEST",
            frameIndex: frameIndex,
            frameCount: 1,
            frameDuration: nil,
            temporalModel: .still
        )
    }
}

actor LaunchDecodeGate {
    private var isStarted = false
    private var isReleased = false
    private var startContinuations: [CheckedContinuation<Void, Never>] = []
    private var releaseContinuations: [CheckedContinuation<Void, Never>] = []

    func waitUntilStarted() async {
        guard !isStarted else { return }
        await withCheckedContinuation { continuation in
            startContinuations.append(continuation)
        }
    }

    func waitUntilReleased() async {
        isStarted = true
        startContinuations.forEach { $0.resume() }
        startContinuations.removeAll()
        guard !isReleased else { return }
        await withCheckedContinuation { continuation in
            releaseContinuations.append(continuation)
        }
    }

    func release() {
        isReleased = true
        releaseContinuations.forEach { $0.resume() }
        releaseContinuations.removeAll()
    }
}

struct ControlledLaunchRasterDecoder: RasterDecoder {
    let gate: LaunchDecodeGate

    func decode(_ url: URL, frameIndex: Int, maxPixelSize: Int) async throws -> RasterDecode {
        await gate.waitUntilReleased()
        try Task.checkCancellation()
        return try await LaunchRasterDecoder().decode(
            url,
            frameIndex: frameIndex,
            maxPixelSize: maxPixelSize
        )
    }
}

struct SelectivelyControlledLaunchRasterDecoder: RasterDecoder {
    let blockedURL: URL
    let gate: LaunchDecodeGate

    func decode(_ url: URL, frameIndex: Int, maxPixelSize: Int) async throws -> RasterDecode {
        if url.standardizedFileURL == blockedURL.standardizedFileURL {
            await gate.waitUntilReleased()
            try Task.checkCancellation()
        }
        return try await LaunchRasterDecoder().decode(
            url,
            frameIndex: frameIndex,
            maxPixelSize: maxPixelSize
        )
    }
}

actor ReloadControlledLaunchRasterDecoder: RasterDecoder {
    let gate: LaunchDecodeGate
    private var calls = 0

    init(gate: LaunchDecodeGate) {
        self.gate = gate
    }

    func decode(_ url: URL, frameIndex: Int, maxPixelSize: Int) async throws -> RasterDecode {
        calls += 1
        if calls > 1 {
            await gate.waitUntilReleased()
            try Task.checkCancellation()
        }
        return try await LaunchRasterDecoder().decode(
            url,
            frameIndex: frameIndex,
            maxPixelSize: maxPixelSize
        )
    }
}

struct FailingLaunchRasterDecoder: RasterDecoder {
    func decode(_: URL, frameIndex _: Int, maxPixelSize _: Int) async throws -> RasterDecode {
        throw PresentationPreparationError.unsupported
    }
}
