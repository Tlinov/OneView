import AppKit
import CoreGraphics
import Foundation
@testable import OneView
@testable import OneViewApplication
import OneViewTestSupport
import SwiftUI
import Testing

struct ViewerHostedZoomIntegrationTests {
    @MainActor
    @Test func hostedViewerZoomRoundTripKeepsTheVisibleCanvasCovered() async throws {
        let harness = try await ViewerHostedZoomHarness.make(pixelSize: CGSize(width: 595, height: 842))
        defer { harness.close() }

        let fitted = try await harness.waitForFittedCanvas()

        harness.zoomIn()
        try await harness.waitForZoomedIn(from: fitted)
        harness.expectCoveredAndVisible()

        harness.zoomOut()
        try await harness.waitForFittedWindow(fitted)
        #expect(harness.currentCanvas.magnification == fitted.magnification)
        harness.expectCoveredAndVisible()
    }
}

@MainActor
private final class ViewerHostedZoomHarness {
    private let pixelSize: CGSize
    private let directory: URL
    private let viewer: ViewerModel
    private let controls: ViewerControls
    private let sizer = ViewerPresentationGeometryController()
    private let display = ViewerDisplayContext(
        visibleFrame: CGRect(x: 0, y: 25, width: 1600, height: 1000),
        backingScale: 2
    )
    private let window = HostedZoomRetinaWindow(
        contentRect: CGRect(x: 200, y: 200, width: 800, height: 500),
        styleMask: [.titled, .resizable, .fullSizeContentView],
        backing: .buffered,
        defer: false
    )

    var currentCanvas: ImageCanvasScrollView {
        guard let contentView = window.contentView,
              let canvas = findZoomCanvas(in: contentView)
        else {
            preconditionFailure("Expected a hosted zoom canvas")
        }
        return canvas
    }

    private init(
        pixelSize: CGSize,
        directory: URL,
        viewer: ViewerModel,
        controls: ViewerControls
    ) {
        self.pixelSize = pixelSize
        self.directory = directory
        self.viewer = viewer
        self.controls = controls
    }

    static func make(pixelSize: CGSize) async throws -> ViewerHostedZoomHarness {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-hosted-zoom-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let imageURL = directory.appendingPathComponent("portrait.png")
        FileManager.default.createFile(atPath: imageURL.path, contents: Data())

        let viewer = ViewerModel(
            pipeline: RasterPipeline(decoder: HostedZoomDecoder(pixelSize: pixelSize)),
            presentationResolver: presentationResolverFixture(.raster)
        )
        let controls = ViewerControls()
        viewer.open(imageURL)
        try await waitForZoomCondition { viewer.zoomTestAssetID == imageURL }
        guard case let .presented(asset, .raster(raster)) = viewer.state else {
            Issue.record("Expected a decoded portrait fixture")
            throw ViewerHostedZoomError.missingDecodedFixture
        }
        let decoded = raster.decode
        #expect(decoded.sourceGeometry == .pixels(pixelSize))
        #expect(decoded.image.width == Int(pixelSize.width))
        #expect(decoded.image.height == Int(pixelSize.height))

        let harness = ViewerHostedZoomHarness(
            pixelSize: pixelSize,
            directory: directory,
            viewer: viewer,
            controls: controls
        )
        harness.host(asset: asset, decoded: decoded)
        return harness
    }

    func close() {
        window.orderOut(nil)
        try? FileManager.default.removeItem(at: directory)
    }

    func waitForFittedCanvas() async throws -> ViewerZoomFittedState {
        _ = try await waitForZoomCanvas(in: #require(window.contentView))
        try await waitForZoomCondition {
            self.layoutHostedView()
            let canvas = self.currentCanvas
            let renderedSize = CGSize(
                width: canvas.imagePointSize.width * canvas.magnification,
                height: canvas.imagePointSize.height * canvas.magnification
            )
            return canvas.imagePointSize == self.expectedPointSize
                && zoomSizesAreClose(self.hostedContentSize, canvas.contentSize)
                && zoomSizesAreClose(renderedSize, canvas.contentSize)
        }
        let canvas = currentCanvas
        #expect(canvas.imagePointSize == expectedPointSize)
        #expect(canvas.documentView?.frame.size == expectedPointSize)
        return ViewerZoomFittedState(
            windowSize: window.frame.size,
            contentSize: canvas.contentSize,
            imagePointSize: canvas.imagePointSize,
            magnification: canvas.magnification
        )
    }

    func zoomIn() {
        controls.perform(.zoomIn)
    }

    func zoomOut() {
        controls.perform(.zoomOut)
    }

    func waitForZoomedIn(from fitted: ViewerZoomFittedState) async throws {
        try await waitForZoomCondition {
            self.layoutHostedView()
            return self.window.frame.width > fitted.windowSize.width
                && self.window.frame.height > fitted.windowSize.height
                && self.currentCanvas.magnification > fitted.magnification
                && zoomSizesAreClose(self.hostedContentSize, self.currentCanvas.contentSize)
        }
    }

    func waitForFittedWindow(_ fitted: ViewerZoomFittedState) async throws {
        try await waitForZoomCondition {
            self.layoutHostedView()
            return self.window.frame.size == fitted.windowSize
                && self.currentCanvas.contentSize == fitted.contentSize
        }
        #expect(window.frame.size == fitted.windowSize)
        #expect(currentCanvas.contentSize == fitted.contentSize)
        #expect(currentCanvas.imagePointSize == fitted.imagePointSize)
    }

    func expectCoveredAndVisible() {
        expectZoomFullBleed(currentCanvas, imagePointSize: expectedPointSize)
        expectZoomVisibleDocument(currentCanvas, imagePointSize: expectedPointSize)
    }

    private var expectedPointSize: CGSize {
        CGSize(
            width: pixelSize.width / display.backingScale,
            height: pixelSize.height / display.backingScale
        )
    }

    private var hostedContentSize: CGSize {
        sizer.mediaViewport(in: window.contentView?.bounds.size ?? .zero)
    }

    private func layoutHostedView() {
        window.contentView?.layoutSubtreeIfNeeded()
    }

    private func host(asset: ImageAsset, decoded: RasterDecode) {
        let rootView = ViewerScreen(
            viewer: viewer,
            controls: controls,
            presentationGeometry: sizer
        )
        .environmentObject(viewer)

        let hostingView = NSHostingView(rootView: rootView)
        hostingView.sizingOptions = []
        let container = NSView(frame: window.contentRect(forFrameRect: window.frame))
        hostingView.frame = container.bounds
        hostingView.autoresizingMask = [.width, .height]
        container.addSubview(hostingView)
        window.contentView = container
        window.orderFrontRegardless()
        sizer.attach(to: window)
        sizer.configureChrome(shown: viewer.showsChrome, presentation: viewer.committedPresentation)
        sizer.fit(
            window: window,
            assetID: asset.id,
            sourceGeometry: decoded.sourceGeometry,
            display: display
        )
        window.contentView?.layoutSubtreeIfNeeded()
    }
}

private enum ViewerHostedZoomError: Error {
    case missingDecodedFixture
}

private struct ViewerZoomFittedState {
    let windowSize: CGSize
    let contentSize: CGSize
    let imagePointSize: CGSize
    let magnification: CGFloat
}

@MainActor
func waitForZoomCanvas(
    in view: NSView,
    excluding excludedCanvas: ImageCanvasScrollView? = nil,
    timeout: Duration = .seconds(5)
) async throws -> ImageCanvasScrollView {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while clock.now < deadline {
        view.layoutSubtreeIfNeeded()
        let matchingCanvas = findZoomCanvas(in: view)
        let isDifferentCanvas = matchingCanvas !== excludedCanvas
        let hasImagePointSize = matchingCanvas?.imagePointSize != .zero
        if isDifferentCanvas, hasImagePointSize {
            return try #require(matchingCanvas)
        }
        try await Task.sleep(for: .milliseconds(10))
    }
    return try #require(findZoomCanvas(in: view))
}

@MainActor
func expectZoomFullBleed(
    _ scrollView: ImageCanvasScrollView,
    imagePointSize: CGSize
) {
    let renderedSize = CGSize(
        width: imagePointSize.width * scrollView.magnification,
        height: imagePointSize.height * scrollView.magnification
    )
    #expect(renderedSize.width >= scrollView.contentSize.width - 0.5)
    #expect(renderedSize.height >= scrollView.contentSize.height - 0.5)
}

@MainActor
func expectZoomVisibleDocument(
    _ scrollView: ImageCanvasScrollView,
    imagePointSize: CGSize
) {
    let visibleRect = scrollView.documentVisibleRect
    let tolerance = 0.5 / max(scrollView.magnification, 1)
    #expect(visibleRect.minX >= -tolerance)
    #expect(visibleRect.minY >= -tolerance)
    #expect(visibleRect.maxX <= imagePointSize.width + tolerance)
    #expect(visibleRect.maxY <= imagePointSize.height + tolerance)
}

func zoomSizesAreClose(_ lhs: CGSize, _ rhs: CGSize) -> Bool {
    abs(lhs.width - rhs.width) < 0.5
        && abs(lhs.height - rhs.height) < 0.5
}

@MainActor
func waitForZoomCondition(
    timeout: Duration = .seconds(5),
    _ condition: @escaping @MainActor () -> Bool
) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while !condition(), clock.now < deadline {
        try await Task.sleep(for: .milliseconds(5))
    }
    #expect(condition())
}

extension ViewerModel {
    var zoomTestAssetID: URL? {
        guard case let .presented(asset, .raster(_)) = state else { return nil }
        return asset.id
    }
}

@MainActor
private func findZoomCanvas(in view: NSView) -> ImageCanvasScrollView? {
    if let canvas = view as? ImageCanvasScrollView { return canvas }
    return view.subviews.lazy.compactMap(findZoomCanvas).first
}

private final class HostedZoomRetinaWindow: NSWindow {
    override var backingScaleFactor: CGFloat {
        2
    }

    override func constrainFrameRect(_ frameRect: NSRect, to _: NSScreen?) -> NSRect {
        frameRect
    }
}

private struct HostedZoomDecoder: RasterDecoder {
    let pixelSize: CGSize

    func decode(_: URL, frameIndex: Int, maxPixelSize _: Int) async throws -> RasterDecode {
        let context = CGContext(
            data: nil,
            width: Int(pixelSize.width),
            height: Int(pixelSize.height),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        return RasterDecode(
            image: context.makeImage()!,
            sourceGeometry: .pixels(pixelSize),
            formatName: "TEST",
            frameIndex: frameIndex,
            frameCount: 1,
            frameDuration: nil,
            temporalModel: .still
        )
    }
}
