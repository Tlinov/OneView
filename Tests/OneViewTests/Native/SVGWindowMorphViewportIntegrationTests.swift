import AppKit
import Foundation
@testable import OneView
@testable import OneViewApplication
import Testing

@Suite(.serialized)
struct SVGWindowMorphViewportIntegrationTests {
    @MainActor
    @Test func hotShapeChangeKeepsTheSVGRootInsideTheVisibleWindowViewport() async throws {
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
        #expect(first.canvasView.bounds.size == fixture.firstSize)
        try await Task.sleep(for: .milliseconds(600))

        delegate.application(application, open: [fixture.secondURL])
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let morphing = try await waitForSVG(
                viewer,
                url: fixture.secondURL,
                in: window,
                targetIsActive: true
            )
            let live = try await viewportState(of: morphing)
            #expect(live.aspectRatio == "none")
            #expect(live.hasMorphViewport)
            #expect(abs(live.rootWidth - live.viewportWidth) < 0.01)
            #expect(abs(live.rootHeight - live.viewportHeight) < 0.01)
        }

        let settled = try await waitForSVG(
            viewer,
            url: fixture.secondURL,
            in: window,
            targetIsActive: false
        )
        let final = try await viewportState(of: settled)
        #expect(!final.hasAuthoredAspectRatio)
        #expect(!final.hasMorphViewport)
        #expect(abs(final.rootWidth - final.viewportWidth) < 0.01)
        #expect(abs(final.rootHeight - final.viewportHeight) < 0.01)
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
                hasMorphViewport: Boolean(window.__oneviewMorphViewport),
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
            hasMorphViewport: #require(payload["hasMorphViewport"] as? Bool),
            rootWidth: #require(payload["rootWidth"] as? NSNumber).doubleValue,
            rootHeight: #require(payload["rootHeight"] as? NSNumber).doubleValue,
            viewportWidth: #require(payload["viewportWidth"] as? NSNumber).doubleValue,
            viewportHeight: #require(payload["viewportHeight"] as? NSNumber).doubleValue
        )
    }
}

private struct SVGViewportState {
    let aspectRatio: String?
    let hasAuthoredAspectRatio: Bool
    let hasMorphViewport: Bool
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
        try Self.writeQuadrants(to: firstURL, size: firstSize)
        try Self.writeQuadrants(to: secondURL, size: secondSize)
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }

    private static func writeQuadrants(to url: URL, size: CGSize) throws {
        let halfWidth = size.width / 2
        let halfHeight = size.height / 2
        try Data(
            """
            <svg xmlns="http://www.w3.org/2000/svg"
                 width="\(size.width)"
                 height="\(size.height)"
                 viewBox="0 0 \(size.width) \(size.height)">
              <rect width="\(halfWidth)" height="\(halfHeight)" fill="#ff0000"/>
              <rect x="\(halfWidth)" width="\(halfWidth)" height="\(halfHeight)" fill="#00ff00"/>
              <rect y="\(halfHeight)" width="\(halfWidth)" height="\(halfHeight)" fill="#0000ff"/>
              <rect x="\(halfWidth)" y="\(halfHeight)" width="\(halfWidth)" height="\(halfHeight)" fill="#ff00ff"/>
            </svg>
            """.utf8
        ).write(to: url)
    }
}

private enum SVGWindowMorphTestError: Error {
    case timedOut(URL)
}
