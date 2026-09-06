import AppKit
import Foundation
@testable import OneView
import Testing
import UniformTypeIdentifiers

@Suite(.serialized)
struct SVGPresentationIntegrationTests {
    @MainActor
    @Test func initialFitCannotStartZoomRecoveryBeforeTheFirstFrame() async throws {
        let fixture = try LiveSVGFixture()
        defer { fixture.cleanUp() }
        var liveFrameReceiptCount = 0
        let frameProbe = WebKitFrameProbe(
            asyncJavaScriptStarter: { _, _, _, completion in
                liveFrameReceiptCount += 1
                completion(.failure(PresentationPreparationError.timedOut))
            }
        )
        let presentation = try SVGPresentationController(
            source: SVGPreparedSourceLoader.loadSynchronously(fixture.url),
            autoplay: false,
            frameProbe: frameProbe
        )
        let viewport = CGSize(width: 420, height: 240)
        let window = NSWindow(
            contentRect: CGRect(origin: CGPoint(x: 100, y: 100), size: viewport),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        let scrollView = ImageCanvasScrollView(frame: CGRect(origin: .zero, size: viewport))
        scrollView.contentScalingMode = .documentResize
        scrollView.documentView = presentation.canvasView
        scrollView.updateImagePointSize(presentation.source.sourceGeometry.size)
        window.contentView = scrollView
        window.orderFrontRegardless()
        defer {
            presentation.invalidate()
            window.orderOut(nil)
        }

        try await Task.sleep(for: .milliseconds(20))
        let viewportController = try #require(presentation.canvasView.viewportController)
        #expect(viewportController.phase == .preparing)
        #expect(liveFrameReceiptCount == 0)
        #expect(!presentation.canvasView.hasMagnificationRecoveryCover)

        try await presentation.prepare()

        let runtimeViewport = try #require(
            try await presentation.evaluateInSVGDocument(
                """
                ({
                  overflow: getComputedStyle(document.documentElement).overflow,
                  installed: Boolean(window.__oneviewViewportStyle)
                })
                """
            ) as? [String: Any]
        )
        #expect(viewportController.phase == .stable)
        #expect(liveFrameReceiptCount == 0)
        #expect(!presentation.canvasView.hasMagnificationRecoveryCover)
        #expect(runtimeViewport["overflow"] as? String == "hidden")
        #expect(runtimeViewport["installed"] as? Bool == true)
    }

    @MainActor
    @Test func webKitPreservesSMILTimeAndWindowMorphOnOneMountedVectorSurface() async throws {
        let fixture = try LiveSVGFixture(preserveAspectRatio: "xMidYMid meet")
        defer { fixture.cleanUp() }
        let presentation = try SVGPresentationController(
            source: SVGPreparedSourceLoader.loadSynchronously(fixture.url),
            autoplay: true
        )
        let window = mountedWindow(for: presentation)
        defer {
            presentation.invalidate()
            window.orderOut(nil)
        }

        try await presentation.prepare()
        #expect(presentation.hasAnimation)
        #expect(presentation.capabilitySnapshot.playback == .authored)

        let first = try await sample(presentation)
        try await Task.sleep(for: .milliseconds(250))
        let advanced = try await sample(presentation)
        #expect(abs(advanced.smilX - first.smilX) > 0.01)

        presentation.pause()
        try await Task.sleep(for: .milliseconds(80))
        let pausedA = try await sample(presentation)
        try await Task.sleep(for: .milliseconds(100))
        let pausedB = try await sample(presentation)
        #expect(abs(pausedA.smilX - pausedB.smilX) < 0.01)

        presentation.togglePlayback()
        try await Task.sleep(for: .milliseconds(150))
        let resumed = try await sample(presentation)
        #expect(abs(resumed.smilX - pausedB.smilX) > 0.01)

        try await assertNativeWindowMorphKeepsOneLogicalViewport(presentation)
    }

    @MainActor
    @Test func playbackCapabilityComesFromTheLoadedDOMRatherThanSourceTextGuessing() async throws {
        let fixture = try StaticStyledSVGFixture()
        defer { fixture.cleanUp() }
        let presentation = try SVGPresentationController(
            source: SVGPreparedSourceLoader.loadSynchronously(fixture.url),
            autoplay: true
        )
        let window = mountedWindow(for: presentation)
        defer {
            presentation.invalidate()
            window.orderOut(nil)
        }

        try await presentation.prepare()

        #expect(!presentation.hasAnimation)
        #expect(!presentation.isPlaying)
        #expect(presentation.capabilitySnapshot.playback == nil)
    }

    @MainActor
    @Test func relativeStylesheetFinishesBeforePlaybackCapabilitiesCommit() async throws {
        let fixture = try RelativeStylesheetSVGFixture()
        defer { fixture.cleanUp() }
        let presentation = try SVGPresentationController(
            source: SVGPreparedSourceLoader.loadSynchronously(fixture.url),
            autoplay: false
        )
        let window = mountedWindow(for: presentation)
        defer {
            presentation.invalidate()
            window.orderOut(nil)
        }

        try await presentation.prepare()
        let value = try await presentation.evaluateInSVGDocument(
            "document.getAnimations()[0]?.playState"
        )

        #expect(presentation.hasAnimation)
        #expect(presentation.capabilitySnapshot.playback == .authored)
        #expect(value as? String == "paused")
    }

    @MainActor
    @Test func preparedSourceCannotBeReplacedBeforeTheWebKitCommit() async throws {
        let fixture = try ExactSourceSVGFixture()
        let relocatedDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-relocated-svg-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: relocatedDirectory,
            withIntermediateDirectories: true
        )
        defer {
            fixture.cleanUp()
            try? FileManager.default.removeItem(at: relocatedDirectory)
        }
        let document = try SVGPreparedSourceLoader.loadSynchronously(fixture.url)
        try fixture.replaceDocumentOnDisk()
        let presentation = SVGPresentationController(source: document, autoplay: false)
        let relocatedURL = relocatedDirectory.appendingPathComponent("renamed.svg")
        presentation.move(to: relocatedURL)
        let window = mountedWindow(for: presentation)
        defer {
            presentation.invalidate()
            window.orderOut(nil)
        }

        try await presentation.prepare()
        let value = try await presentation.evaluateInSVGDocument(
            """
            (() => {
              const shape = document.getElementById('prepared');
              return {
                prepared: Boolean(shape),
                replacement: Boolean(document.getElementById('replacement')),
                fill: shape ? getComputedStyle(shape).fill : null
              };
            })()
            """
        )
        let payload = try #require(value as? [String: Any])
        let pasteboard = NSPasteboard(name: .init("oneview-svg-exact-\(UUID().uuidString)"))
        presentation.canvasView.inputSurface.copyContent(to: pasteboard)

        #expect(payload["prepared"] as? Bool == true)
        #expect(payload["replacement"] as? Bool == false)
        #expect(payload["fill"] as? String == "rgb(10, 20, 30)")
        #expect(
            pasteboard.data(forType: .init(UTType.svg.identifier)) == document.sourceData
        )
        #expect(pasteboard.string(forType: .fileURL) == relocatedURL.absoluteString)
        #expect(document.resourceRoot == fixture.directory.resolvingSymlinksInPath())
        #expect(try Data(contentsOf: fixture.url) != document.sourceData)
    }
}

private extension SVGPresentationIntegrationTests {
    @MainActor
    func assertNativeWindowMorphKeepsOneLogicalViewport(
        _ presentation: SVGPresentationController
    ) async throws {
        let canvas = presentation.canvasView
        let targetViewport = CGSize(width: 800, height: 400)
        let intermediateViewports = [
            CGSize(width: 200, height: 500),
            CGSize(width: 350, height: 475),
            CGSize(width: 500, height: 450),
            CGSize(width: 650, height: 425),
        ]
        let revision: UInt64 = 7
        beginNativeWindowMorph(
            on: canvas,
            initialViewport: intermediateViewports[0],
            targetViewport: targetViewport,
            revision: revision
        )
        try await waitUntil("stable logical SVG viewport") {
            guard let state = try? await documentViewportState(of: presentation) else {
                return false
            }
            return state.aspectRatio == "xMidYMid meet"
                && !state.hasRuntimeMorphState
                && state.rootMatchesViewport
        }
        let stableViewport = try await documentViewportState(of: presentation)
        let animationBefore = try await sample(presentation)
        try await assertIntermediateNativeSurfaces(
            presentation,
            viewports: intermediateViewports,
            targetViewport: targetViewport,
            revision: revision,
            stableViewport: stableViewport
        )
        try await Task.sleep(for: .milliseconds(120))
        let animationDuring = try await sample(presentation)
        #expect(abs(animationDuring.smilX - animationBefore.smilX) > 0.01)

        canvas.frame.size = targetViewport
        canvas.layoutSubtreeIfNeeded()
        canvas.imageCanvasWindowSurfaceTransitionDidChange(.retired(revision: revision))
        try await waitUntil("settled native SVG surface") {
            guard let state = try? await documentViewportState(of: presentation) else {
                return false
            }
            return state.aspectRatio == "xMidYMid meet"
                && !state.hasRuntimeMorphState
                && state.rootMatchesViewport
        }
        let settled = canvas.nativeSurfaceGeometry
        #expect(settled.transitionRevision == nil)
        #expect(settled.rendererViewport == targetViewport)
        #expect(svgFramesMatch(settled.visibleFrame, canvas.bounds))
        assertStaleSurfaceChangesAreIgnored(on: canvas, after: revision)
    }

    @MainActor
    func beginNativeWindowMorph(
        on canvas: SVGCanvasView,
        initialViewport: CGSize,
        targetViewport: CGSize,
        revision: UInt64
    ) {
        canvas.autoresizingMask = []
        canvas.frame.size = initialViewport
        canvas.layoutSubtreeIfNeeded()
        canvas.imageCanvasSetMagnification(
            2,
            centeredAt: CGPoint(x: initialViewport.width / 2, y: initialViewport.height / 2)
        )
        canvas.imageCanvasWindowSurfaceTransitionDidChange(
            .active(
                ImageCanvasWindowSurfaceTransition(
                    revision: revision,
                    targetViewport: targetViewport
                )
            )
        )
    }

    @MainActor
    func assertIntermediateNativeSurfaces(
        _ presentation: SVGPresentationController,
        viewports: [CGSize],
        targetViewport: CGSize,
        revision: UInt64,
        stableViewport: SVGDocumentViewportState
    ) async throws {
        let canvas = presentation.canvasView
        for viewport in viewports {
            canvas.frame.size = viewport
            canvas.layoutSubtreeIfNeeded()
            let geometry = canvas.nativeSurfaceGeometry
            #expect(geometry.transitionRevision == revision)
            #expect(geometry.rendererViewport == targetViewport)
            #expect(svgFramesMatch(geometry.visibleFrame, canvas.bounds))
            let liveViewport = try await documentViewportState(of: presentation)
            #expect(liveViewport.aspectRatio == stableViewport.aspectRatio)
            #expect(!liveViewport.hasRuntimeMorphState)
            #expect(abs(liveViewport.viewportWidth - stableViewport.viewportWidth) < 0.01)
            #expect(abs(liveViewport.viewportHeight - stableViewport.viewportHeight) < 0.01)
            #expect(liveViewport.rootMatchesViewport)
        }
    }

    @MainActor
    func assertStaleSurfaceChangesAreIgnored(on canvas: SVGCanvasView, after revision: UInt64) {
        let latestTarget = CGSize(width: 900, height: 450)
        canvas.imageCanvasWindowSurfaceTransitionDidChange(
            .active(
                ImageCanvasWindowSurfaceTransition(
                    revision: revision + 1,
                    targetViewport: CGSize(width: 600, height: 300)
                )
            )
        )
        canvas.imageCanvasWindowSurfaceTransitionDidChange(
            .active(
                ImageCanvasWindowSurfaceTransition(
                    revision: revision + 2,
                    targetViewport: latestTarget
                )
            )
        )
        canvas.imageCanvasWindowSurfaceTransitionDidChange(
            .retired(revision: revision + 1)
        )
        #expect(canvas.nativeSurfaceGeometry.transitionRevision == revision + 2)
        #expect(canvas.nativeSurfaceGeometry.rendererViewport == latestTarget)
        canvas.imageCanvasWindowSurfaceTransitionDidChange(
            .active(
                ImageCanvasWindowSurfaceTransition(
                    revision: revision + 1,
                    targetViewport: CGSize(width: 300, height: 600)
                )
            )
        )
        #expect(canvas.nativeSurfaceGeometry.transitionRevision == revision + 2)
        #expect(canvas.nativeSurfaceGeometry.rendererViewport == latestTarget)
        canvas.imageCanvasWindowSurfaceTransitionDidChange(
            .retired(revision: revision + 2)
        )
        #expect(canvas.nativeSurfaceGeometry.transitionRevision == nil)
    }

    @MainActor
    func documentViewportState(
        of presentation: SVGPresentationController
    ) async throws -> SVGDocumentViewportState {
        let value = try await presentation.evaluateInSVGDocument(
            """
            (() => {
              const root = document.documentElement;
              const bounds = root.getBoundingClientRect();
              return {
                aspectRatio: root.getAttribute('preserveAspectRatio'),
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
        return try SVGDocumentViewportState(
            aspectRatio: payload["aspectRatio"] as? String,
            hasRuntimeMorphState: #require(payload["hasRuntimeMorphState"] as? Bool),
            rootWidth: #require(payload["rootWidth"] as? NSNumber).doubleValue,
            rootHeight: #require(payload["rootHeight"] as? NSNumber).doubleValue,
            viewportWidth: #require(payload["viewportWidth"] as? NSNumber).doubleValue,
            viewportHeight: #require(payload["viewportHeight"] as? NSNumber).doubleValue
        )
    }
}

private struct SVGDocumentViewportState {
    let aspectRatio: String?
    let hasRuntimeMorphState: Bool
    let rootWidth: Double
    let rootHeight: Double
    let viewportWidth: Double
    let viewportHeight: Double

    var rootMatchesViewport: Bool {
        abs(rootWidth - viewportWidth) < 0.01
            && abs(rootHeight - viewportHeight) < 0.01
    }
}
