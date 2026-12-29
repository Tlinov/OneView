import AppKit
import Foundation
@testable import OneView
import Testing
import UniformTypeIdentifiers

@Suite(.serialized)
struct SVGPresentationIntegrationTests {
    @MainActor
    @Test func cancellingTheLastSVGPreparationWaiterCancelsAStalledDOMProbe() async throws {
        let fixture = try LiveSVGFixture()
        defer { fixture.cleanUp() }
        let source = try SVGPreparedSourceLoader.loadSynchronously(fixture.url)
        var started = false
        let probe = WebKitFrameProbe(javaScriptStarter: { _, _, _ in started = true })
        let reader = SVGPresentationController(
            source: source, autoplay: false, frameProbe: probe,
            readinessPolicy: SVGReadinessPolicy(navigationTimeout: .seconds(4), documentReadyTimeout: .seconds(2))
        )
        defer { reader.invalidate() }
        let preparing = Task { try await reader.prepare() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(4))
        while !started, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(started)
        preparing.cancel()
        await #expect(throws: CancellationError.self) { try await preparing.value }
    }

    @MainActor
    @Test func initialFitStagesOneScaleBeforeReadinessAndConfirmsItsFirstFrame() async throws {
        let fixture = try LiveSVGFixture()
        defer { fixture.cleanUp() }
        let source = try SVGPreparedSourceLoader.loadSynchronously(fixture.url)
        var liveFrameReceiptCount = 0
        var snapshotCount = 0
        let frameProbe = WebKitFrameProbe(
            snapshotStarter: { webView, configuration, completion in
                #expect(configuration.rect == webView.bounds)
                #expect(configuration.snapshotWidth?.doubleValue == 320)
                #expect(configuration.afterScreenUpdates)
                Task { @MainActor in
                    await Task.yield()
                    #expect(liveFrameReceiptCount == 0)
                    snapshotCount += 1
                    completion(.success(NSImage(size: webView.bounds.size)))
                }
            },
            asyncJavaScriptStarter: { webView, _, _, completion in
                #expect(snapshotCount == 1)
                liveFrameReceiptCount += 1
                completion(.success([
                    "width": webView.bounds.width / webView.magnification,
                    "height": webView.bounds.height / webView.magnification,
                    "scale": webView.magnification,
                    "rootWidth": source.sourceGeometry.size.width,
                    "rootHeight": source.sourceGeometry.size.height,
                ]))
            }
        )
        let presentation = SVGPresentationController(source: source, autoplay: false, frameProbe: frameProbe)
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
        NativeTestApplication.order(window)
        defer {
            presentation.invalidate()
            window.orderOut(nil)
        }

        try await Task.sleep(for: .milliseconds(20))
        let stagedMagnification = scrollView.presentationMagnification
        #expect(abs(presentation.canvasView.renderingScale - stagedMagnification) < 0.001)
        #expect(liveFrameReceiptCount == 0 && snapshotCount == 0)

        try await presentation.prepare()

        let runtimeViewport = try await viewportStyle(in: presentation)
        #expect(abs(presentation.canvasView.renderingScale - stagedMagnification) < 0.001)
        #expect(liveFrameReceiptCount == 1 && snapshotCount == 1)
        #expect(runtimeViewport["overflow"] as? String == "hidden")
        #expect(runtimeViewport["installed"] as? Bool == true)
    }

    @MainActor
    private func viewportStyle(in presentation: SVGPresentationController) async throws -> [String: Any] {
        let runtimeValue = try await presentation.evaluateInSVGDocument(
            """
            ({
              overflow: getComputedStyle(document.documentElement).overflow,
              installed: Boolean(window.__oneviewViewportStyle)
            })
            """
        )
        return try #require(runtimeValue as? [String: Any])
    }

    @MainActor
    @Test(arguments: [
        ("max-width: 100%; height: auto", 0.5),
        ("max-height: 100%; width: auto", 0.5),
        ("min-width: 100%; min-height: 100%", 1.5),
    ])
    func responsiveRootKeepsItsLogicalSizeAtInitialZoom(style: String, scale: Double) async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).svg")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("""
        <svg xmlns="http://www.w3.org/2000/svg" class="chart" width="800" height="600" viewBox="0 0 800 600">
          <style>.chart:root { \(style) }</style>
          <rect width="100%" height="100%" fill="blue"/>
        </svg>
        """.utf8).write(to: url)
        let presentation = try SVGPresentationController(
            source: SVGPreparedSourceLoader.loadSynchronously(url),
            autoplay: false
        )
        let window = mountedWindow(for: presentation)
        defer {
            presentation.invalidate()
            window.orderOut(nil)
        }
        presentation.stageInitialViewport(
            CGSize(width: 800 * scale, height: 600 * scale),
            backingScale: window.backingScaleFactor
        )

        try await presentation.prepare()

        let state = try await documentViewportState(of: presentation)
        #expect(presentation.canvasView.renderingScale == CGFloat(scale))
        #expect(abs(state.rootWidth - 800) < 0.01)
        #expect(abs(state.rootHeight - 600) < 0.01)
    }

    @MainActor
    @Test func webKitPreservesSMILTimeAcrossPairedVectorScales() async throws {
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

        try await assertPairedVectorScalesKeepOneLogicalViewport(presentation)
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
        let expectedRoot = try EmbeddedDocumentResourceRoot(fixture.directory)
        #expect(document.resourceRoot == expectedRoot)
        #expect(try Data(contentsOf: fixture.url) != document.sourceData)
    }
}

private extension SVGPresentationIntegrationTests {
    @MainActor
    func assertPairedVectorScalesKeepOneLogicalViewport(
        _ presentation: SVGPresentationController
    ) async throws {
        let canvas = presentation.canvasView
        let sourceSize = CGSize(width: 400, height: 200)
        let magnifications = [CGFloat(0.75), 0.875, 1.25, 1.625, 2]
        canvas.autoresizingMask = []
        let animationBefore = try await sample(presentation)
        for magnification in magnifications {
            let viewport = CGSize(
                width: sourceSize.width * magnification,
                height: sourceSize.height * magnification
            )
            canvas.frame.size = viewport
            canvas.layoutSubtreeIfNeeded()
            canvas.imageCanvasSetMagnification(magnification, centeredAt: .zero)
            try await canvas.imageCanvasConfirmWindowFrame(
                ImageCanvasWindowFrameRequest(
                    rendererSize: viewport,
                    documentRect: canvas.bounds
                )
            )
            let geometry = canvas.nativeSurfaceGeometry
            #expect(geometry.rendererViewport == viewport)
            #expect(svgFramesMatch(geometry.visibleFrame, canvas.bounds))
            #expect(canvas.renderingView.layer?.affineTransform().isIdentity == true)
            let state = try await documentViewportState(of: presentation)
            #expect(state.aspectRatio == "xMidYMid meet")
            #expect(!state.hasRuntimeMorphState)
            #expect(abs(state.rootWidth - 400) < 0.01)
            #expect(abs(state.rootHeight - 200) < 0.01)
            #expect(abs(state.viewportWidth - 400) <= 1.001)
            #expect(abs(state.viewportHeight - 200) <= 1.001)
        }
        try await Task.sleep(for: .milliseconds(120))
        let animationAfter = try await sample(presentation)
        #expect(abs(animationAfter.smilX - animationBefore.smilX) > 0.01)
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
}
