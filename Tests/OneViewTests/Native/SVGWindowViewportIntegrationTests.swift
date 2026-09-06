import AppKit
import Foundation
@testable import OneView
@testable import OneViewApplication
import Testing

@Suite(.serialized)
struct SVGWindowViewportIntegrationTests {
    @MainActor
    @Test func hotShapeChangeCommitsOneDirectVectorViewportWithoutDeformation() async throws {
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

        let first = try await waitForSVG(viewer, url: fixture.firstURL, in: window)
        try assertDirectSurface(first, in: window)

        delegate.application(application, open: [fixture.secondURL])
        let second = try await waitForSVG(viewer, url: fixture.secondURL, in: window)
        try assertDirectSurface(second, in: window)
        #expect(second.canvasView !== first.canvasView)
    }

    @MainActor
    @Test func directRendererTracksEveryNativeResizeWithAnIdentityLayer() async throws {
        let fixture = try QuadrantSVGFixture(size: CGSize(width: 400, height: 200))
        defer { fixture.cleanUp() }
        let presentation = try SVGPresentationController(
            source: SVGPreparedSourceLoader.loadSynchronously(fixture.url),
            autoplay: false
        )
        let window = NSWindow(
            contentRect: CGRect(x: 100, y: 100, width: 400, height: 200),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = presentation.canvasView
        window.orderFrontRegardless()
        defer {
            presentation.invalidate()
            window.orderOut(nil)
            window.close()
        }
        try await presentation.prepare()

        for magnification in [CGFloat(0.75), 1, 1.5, 2] {
            let viewport = CGSize(width: 400 * magnification, height: 200 * magnification)
            window.setContentSize(viewport)
            window.contentView?.layoutSubtreeIfNeeded()
            let surface = presentation.canvasView.nativeSurfaceGeometry
            #expect(surface.rendererViewport == viewport)
            #expect(svgFramesMatch(surface.visibleFrame, presentation.canvasView.bounds))
            #expect(presentation.canvasView.renderingView.magnification == 1)
            #expect(presentation.canvasView.renderingView.layer?.affineTransform().isIdentity == true)
        }
    }

    @MainActor
    private func assertDirectSurface(
        _ presentation: SVGPresentationController,
        in window: NSWindow
    ) throws {
        let scrollView = try #require(
            presentation.canvasView.enclosingScrollView as? ImageCanvasScrollView
        )
        let surface = presentation.canvasView.nativeSurfaceGeometry
        #expect(scrollView.windowTargetViewport == nil)
        #expect(surface.rendererViewport == presentation.canvasView.bounds.size)
        #expect(svgFramesMatch(surface.visibleFrame, presentation.canvasView.bounds))
        #expect(presentation.canvasView.renderingView.layer?.affineTransform().isIdentity == true)
        #expect(window.isVisible)
    }

    @MainActor
    private func waitForSVG(
        _ viewer: ViewerModel,
        url: URL,
        in window: NSWindow
    ) async throws -> SVGPresentationController {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while ContinuousClock.now < deadline {
            window.contentView?.layoutSubtreeIfNeeded()
            let presentation = viewer.svgPresentationForLaunchTest
            let isMounted = presentation?.fileURL.standardizedFileURL
                == url.standardizedFileURL
                && presentation?.canvasView.window === window
                && window.isVisible
            if let presentation, isMounted {
                return presentation
            }
            try await Task.sleep(for: .milliseconds(2))
        }
        throw SVGWindowViewportTestError.timedOut(url)
    }
}

private struct SVGShapeChangeFixture {
    let directory: URL
    let firstURL: URL
    let secondURL: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-svg-shape-change-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        firstURL = directory.appendingPathComponent("01.svg")
        secondURL = directory.appendingPathComponent("02.svg")
        try writeQuadrantSVG(to: firstURL, size: CGSize(width: 390, height: 800))
        try writeQuadrantSVG(to: secondURL, size: CGSize(width: 1600, height: 780))
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }
}

private enum SVGWindowViewportTestError: Error {
    case timedOut(URL)
}
