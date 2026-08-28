import AppKit
import Foundation
@testable import OneView
@testable import OneViewApplication
import Testing
@preconcurrency import WebKit

@Suite(.serialized)
struct SVGWindowMorphViewportIntegrationTests {
    @MainActor
    @Test func hotShapeChangeDeformsOneCompleteNativeSVGSurface() async throws {
        let fixture = try SVGShapeChangeFixture()
        defer { fixture.remove() }
        let viewer = ViewerModel()
        let delegate = OneViewApplicationDelegate(viewer: viewer)
        let application = NSApplication.shared
        let existingWindows = Set(application.windows.map(ObjectIdentifier.init))

        delegate.application(application, open: [fixture.firstURL])
        delegate.applicationDidFinishLaunching(
            Notification(name: NSApplication.didFinishLaunchingNotification)
        )
        let window = try #require(application.windows.first {
            !existingWindows.contains(ObjectIdentifier($0))
        })
        defer {
            window.orderOut(nil)
            window.close()
        }

        let first = try await waitForSVG(
            viewer,
            url: fixture.firstURL,
            in: window,
            targetIsActive: false
        )
        let initialSurface = first.canvasView.nativeSurfaceGeometry
        #expect(initialSurface.transitionRevision == nil)
        #expect(svgFramesMatch(initialSurface.visibleFrame, first.canvasView.bounds))
        #expect(abs(
            first.canvasView.bounds.width / first.canvasView.bounds.height
                - fixture.firstSize.width / fixture.firstSize.height
        ) < 0.002)
        try await Task.sleep(for: .milliseconds(600))

        delegate.application(application, open: [fixture.secondURL])
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            try await assertActiveMorph(
                viewer,
                url: fixture.secondURL,
                in: window
            )
        }
        try await assertSettledMorph(
            viewer,
            url: fixture.secondURL,
            in: window
        )
    }

    @MainActor
    @Test func nativeExecutorKeepsEveryQuadrantAtTwoTimesMagnification() async throws {
        let fixture = try QuadrantSVGFixture(size: CGSize(width: 400, height: 200))
        defer { fixture.cleanUp() }
        let presentation = try SVGPresentationController(
            source: SVGPreparedSourceLoader.loadSynchronously(fixture.url),
            autoplay: false
        )
        let canvas = presentation.canvasView
        let initialViewport = CGSize(width: 200, height: 500)
        let targetViewport = CGSize(width: 800, height: 400)
        let window = NSWindow(
            contentRect: CGRect(origin: CGPoint(x: 100, y: 100), size: initialViewport),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = canvas
        window.orderFrontRegardless()
        defer {
            presentation.invalidate()
            window.orderOut(nil)
            window.close()
        }

        try await presentation.prepare()
        canvas.imageCanvasSetMagnification(
            2,
            centeredAt: CGPoint(x: initialViewport.width / 2, y: initialViewport.height / 2)
        )
        canvas.imageCanvasWindowSurfaceTransitionDidChange(
            .active(
                ImageCanvasWindowSurfaceTransition(
                    revision: 42,
                    targetViewport: targetViewport
                )
            )
        )
        let rendererPixels = try await snapshotPixels(of: canvas.renderingView)
        #expect(quadrantPalette(in: rendererPixels) == Set([1, 2, 4, 5]))

        for viewport in [
            initialViewport,
            CGSize(width: 350, height: 475),
            CGSize(width: 500, height: 450),
            CGSize(width: 650, height: 425),
        ] {
            window.setContentSize(viewport)
            window.contentView?.layoutSubtreeIfNeeded()
            let geometry = canvas.nativeSurfaceGeometry
            #expect(geometry.transitionRevision == 42)
            #expect(geometry.rendererViewport == targetViewport)
            #expect(svgFramesMatch(geometry.visibleFrame, canvas.bounds))
        }

        window.setContentSize(targetViewport)
        window.contentView?.layoutSubtreeIfNeeded()
        canvas.imageCanvasWindowSurfaceTransitionDidChange(.retired(revision: 42))
        #expect(canvas.nativeSurfaceGeometry.transitionRevision == nil)
        #expect(svgFramesMatch(canvas.nativeSurfaceGeometry.visibleFrame, canvas.bounds))
    }

    @MainActor
    private func assertActiveMorph(
        _ viewer: ViewerModel,
        url: URL,
        in window: NSWindow
    ) async throws {
        let morphing = try await waitForSVG(
            viewer,
            url: url,
            in: window,
            targetIsActive: true
        )
        let live = try await viewportState(of: morphing)
        let scrollView = try #require(
            morphing.canvasView.enclosingScrollView as? ImageCanvasScrollView
        )
        let targetViewport = try #require(scrollView.windowTargetViewport)
        let surface = morphing.canvasView.nativeSurfaceGeometry
        #expect(live.aspectRatio == nil)
        #expect(!live.hasRuntimeMorphState)
        #expect(abs(live.rootWidth - live.viewportWidth) * window.backingScaleFactor <= 1)
        #expect(abs(live.rootHeight - live.viewportHeight) * window.backingScaleFactor <= 1)
        #expect(surface.transitionRevision != nil)
        #expect(surface.rendererViewport == targetViewport)
        #expect(svgFramesMatch(surface.visibleFrame, morphing.canvasView.bounds))
        let rendererPixels = try await snapshotPixels(of: morphing.canvasView.renderingView)
        #expect(quadrantPalette(in: rendererPixels) == Set([1, 2, 4, 5]))
    }

    @MainActor
    private func assertSettledMorph(
        _ viewer: ViewerModel,
        url: URL,
        in window: NSWindow
    ) async throws {
        let settled = try await waitForSVG(
            viewer,
            url: url,
            in: window,
            targetIsActive: false
        )
        let final = try await viewportState(of: settled)
        let finalSurface = settled.canvasView.nativeSurfaceGeometry
        #expect(!final.hasAuthoredAspectRatio)
        #expect(!final.hasRuntimeMorphState)
        #expect(abs(final.rootWidth - final.viewportWidth) * window.backingScaleFactor <= 1)
        #expect(abs(final.rootHeight - final.viewportHeight) * window.backingScaleFactor <= 1)
        #expect(finalSurface.transitionRevision == nil)
        #expect(svgFramesMatch(finalSurface.visibleFrame, settled.canvasView.bounds))
    }

    @MainActor
    private func waitForSVG(
        _ viewer: ViewerModel,
        url: URL,
        in window: NSWindow,
        targetIsActive: Bool
    ) async throws -> SVGPresentationController {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while ContinuousClock.now < deadline {
            window.contentView?.layoutSubtreeIfNeeded()
            if let presentation = matchingSVG(
                viewer,
                url: url,
                window: window,
                targetIsActive: targetIsActive
            ) {
                return presentation
            }
            try await Task.sleep(for: .milliseconds(2))
        }
        throw SVGWindowMorphTestError.timedOut(url)
    }

    @MainActor
    private func matchingSVG(
        _ viewer: ViewerModel,
        url: URL,
        window: NSWindow,
        targetIsActive: Bool
    ) -> SVGPresentationController? {
        guard let presentation = viewer.svgPresentationForLaunchTest,
              presentation.fileURL.standardizedFileURL == url.standardizedFileURL,
              presentation.canvasView.window === window,
              window.isVisible,
              let scrollView = presentation.canvasView.enclosingScrollView
              as? ImageCanvasScrollView,
              (scrollView.windowTargetViewport != nil) == targetIsActive
        else { return nil }
        return presentation
    }

    @MainActor
    private func viewportState(
        of presentation: SVGPresentationController
    ) async throws -> SVGViewportState {
        let value = try await presentation.evaluateInSVGDocument(
            """
            (() => {
              const root = document.documentElement;
              const bounds = root.getBoundingClientRect();
              return {
                aspectRatio: root.getAttribute('preserveAspectRatio'),
                hasAuthoredAspectRatio: root.hasAttribute('preserveAspectRatio'),
                hasRuntimeMorphState: Object.prototype.hasOwnProperty.call(
                  window,
                  '__oneviewMorphViewport'
                ) || Object.prototype.hasOwnProperty.call(window, '__oneviewAspectRatio'),
                rootWidth: bounds.width,
                rootHeight: bounds.height,
                viewportWidth: window.visualViewport?.width ?? window.innerWidth,
                viewportHeight: window.visualViewport?.height ?? window.innerHeight
              };
            })()
            """
        )
        let payload = try #require(value as? [String: Any])
        return try SVGViewportState(
            aspectRatio: payload["aspectRatio"] as? String,
            hasAuthoredAspectRatio: #require(payload["hasAuthoredAspectRatio"] as? Bool),
            hasRuntimeMorphState: #require(payload["hasRuntimeMorphState"] as? Bool),
            rootWidth: #require(payload["rootWidth"] as? NSNumber).doubleValue,
            rootHeight: #require(payload["rootHeight"] as? NSNumber).doubleValue,
            viewportWidth: #require(payload["viewportWidth"] as? NSNumber).doubleValue,
            viewportHeight: #require(payload["viewportHeight"] as? NSNumber).doubleValue
        )
    }

    @MainActor
    private func snapshotPixels(of webView: WKWebView) async throws -> CGImage {
        let configuration = WKSnapshotConfiguration()
        configuration.rect = webView.bounds
        let image = try await withCheckedThrowingContinuation { continuation in
            webView.takeSnapshot(with: configuration) { image, error in
                if let image {
                    continuation.resume(returning: image)
                } else {
                    continuation.resume(
                        throwing: error ?? SVGWindowMorphTestError.snapshotUnavailable
                    )
                }
            }
        }
        return try #require(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
    }

    private func quadrantPalette(in image: CGImage) -> Set<Int> {
        let bytesPerRow = image.width * 4
        var bytes = Data(count: bytesPerRow * image.height)
        bytes.withUnsafeMutableBytes { storage in
            guard let context = CGContext(
                data: storage.baseAddress,
                width: image.width,
                height: image.height,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                    | CGBitmapInfo.byteOrder32Big.rawValue
            ) else { return }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return bytes.withUnsafeBytes { storage in
            let samples = [
                (image.width / 4, image.height / 4),
                (image.width * 3 / 4, image.height / 4),
                (image.width / 4, image.height * 3 / 4),
                (image.width * 3 / 4, image.height * 3 / 4),
            ]
            return Set(samples.map { column, row in
                let offset = row * bytesPerRow + column * 4
                let red = storage[offset]
                let green = storage[offset + 1]
                let blue = storage[offset + 2]
                return (red > 160 ? 1 : 0)
                    | (green > 160 ? 2 : 0)
                    | (blue > 160 ? 4 : 0)
            })
        }
    }
}

private struct SVGViewportState {
    let aspectRatio: String?
    let hasAuthoredAspectRatio: Bool
    let hasRuntimeMorphState: Bool
    let rootWidth: Double
    let rootHeight: Double
    let viewportWidth: Double
    let viewportHeight: Double
}

private struct SVGShapeChangeFixture {
    let directory: URL
    let firstURL: URL
    let secondURL: URL
    let firstSize = CGSize(width: 390, height: 800)
    let secondSize = CGSize(width: 1600, height: 780)

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-svg-shape-morph-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        firstURL = directory.appendingPathComponent("01.svg")
        secondURL = directory.appendingPathComponent("02.svg")
        try writeQuadrantSVG(to: firstURL, size: firstSize)
        try writeQuadrantSVG(to: secondURL, size: secondSize)
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }
}

private enum SVGWindowMorphTestError: Error {
    case timedOut(URL)
    case snapshotUnavailable
}
