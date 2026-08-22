import AppKit
import Foundation
@testable import OneView
import Testing
import UniformTypeIdentifiers
@preconcurrency import WebKit

@Suite(.serialized)
struct SVGPresentationIntegrationTests {
    @MainActor
    @Test func webKitPreservesSMILTimeAndWindowMorphOnOneMountedVectorSurface() async throws {
        let fixture = try LiveSVGFixture(preserveAspectRatio: "xMidYMid meet")
        defer { fixture.cleanUp() }
        let presentation = try SVGPresentationController(
            document: SVGDocumentLoader.loadSynchronously(fixture.url),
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
        _ = try await presentation.evaluateInSVGDocument(
            """
            window.__oneviewNetworkResult = 'pending';
            fetch('https://example.invalid/blocked')
              .then(() => { window.__oneviewNetworkResult = 'loaded'; })
              .catch(() => { window.__oneviewNetworkResult = 'blocked'; });
            true
            """
        )
        try await waitUntil("SVG network isolation") {
            let value = try? await presentation.evaluateInSVGDocument(
                "window.__oneviewNetworkResult"
            )
            return value as? String == "blocked"
        }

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

        presentation.canvasView.imageCanvasWindowTargetDidChange(isActive: true)
        try await waitUntil("SVG morph stretch") {
            let value = try? await presentation.evaluateInSVGDocument(
                "document.documentElement.getAttribute('preserveAspectRatio')"
            )
            return value as? String == "none"
        }
        presentation.canvasView.imageCanvasWindowTargetDidChange(isActive: false)
        try await waitUntil("authored aspect ratio restoration") {
            let value = try? await presentation.evaluateInSVGDocument(
                "document.documentElement.getAttribute('preserveAspectRatio')"
            )
            return value as? String == "xMidYMid meet"
        }
    }

    @MainActor
    @Test func playbackCapabilityComesFromTheLoadedDOMRatherThanSourceTextGuessing() async throws {
        let fixture = try StaticStyledSVGFixture()
        defer { fixture.cleanUp() }
        let presentation = try SVGPresentationController(
            document: SVGDocumentLoader.loadSynchronously(fixture.url),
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
            document: SVGDocumentLoader.loadSynchronously(fixture.url),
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
    @Test func vectorZoomResizesTheSurfaceAndUsesWebKitMagnification() async throws {
        let fixture = try LiveSVGFixture()
        defer { fixture.cleanUp() }
        let presentation = try SVGPresentationController(
            document: SVGDocumentLoader.loadSynchronously(fixture.url),
            autoplay: false
        )
        let window = mountedWindow(for: presentation)
        defer {
            presentation.invalidate()
            window.orderOut(nil)
        }
        try await presentation.prepare()

        let scrollView = ImageCanvasScrollView(frame: presentation.canvasView.bounds)
        scrollView.contentScalingMode = .documentResize
        scrollView.documentView = presentation.canvasView
        scrollView.updateImagePointSize(presentation.document.sourceGeometry.size)
        scrollView.layoutSubtreeIfNeeded()
        scrollView.fitImage()
        let fittedMagnification = scrollView.presentationMagnification

        scrollView.changeMagnification(by: 1.5)

        let expectedMagnification = fittedMagnification * 1.5
        for subview in presentation.canvasView.subviews {
            #expect(abs(subview.frame.width - presentation.canvasView.bounds.width) < 0.001)
            #expect(abs(subview.frame.height - presentation.canvasView.bounds.height) < 0.001)
        }
        let enlargedEdge = CGPoint(
            x: presentation.canvasView.bounds.maxX - 1,
            y: presentation.canvasView.bounds.midY
        )
        #expect(presentation.canvasView.hitTest(enlargedEdge) === presentation.canvasView.inputSurface)
        #expect(
            abs(presentation.canvasView.renderingMagnification - expectedMagnification) < 0.001
        )
        #expect(
            presentation.canvasView.frame.size == CGSize(
                width: 400 * expectedMagnification,
                height: 200 * expectedMagnification
            )
        )
    }

    @MainActor
    @Test func zoomedLiveSVGHandsAnEdgeDragToFileNavigationWithoutOverscroll() async throws {
        let fixture = try LiveSVGFixture()
        defer { fixture.cleanUp() }
        let presentation = try SVGPresentationController(
            document: SVGDocumentLoader.loadSynchronously(fixture.url),
            autoplay: false
        )
        let window = mountedWindow(for: presentation)
        defer {
            presentation.invalidate()
            window.orderOut(nil)
        }
        try await presentation.prepare()

        let viewport = CGSize(width: 400, height: 200)
        let scrollView = ImageCanvasScrollView(frame: CGRect(origin: .zero, size: viewport))
        scrollView.contentScalingMode = .documentResize
        scrollView.documentView = presentation.canvasView
        scrollView.updateImagePointSize(presentation.document.sourceGeometry.size)
        window.contentView = scrollView
        scrollView.layoutSubtreeIfNeeded()
        scrollView.fitImage()
        let fittedMagnification = scrollView.presentationMagnification
        scrollView.changeMagnification(by: 2)
        scrollView.contentView.scroll(to: CGPoint(x: 200, y: 0))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        var directions: [NavigationDirection] = []
        scrollView.navigateHorizontally = { directions.append($0) }
        let webView = try #require(
            presentation.canvasView.subviews.compactMap { $0 as? WKWebView }.first
        )

        try webView.scrollWheel(with: #require(horizontalScrollEvent(
            delta: 20,
            phase: .began
        )))
        #expect(directions.isEmpty)
        scrollView.contentView.scroll(to: CGPoint(x: 0, y: 0))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        let edgeOrigin = scrollView.contentView.bounds.origin
        try webView.scrollWheel(with: #require(horizontalScrollEvent(
            delta: 47,
            phase: .changed
        )))
        #expect(directions.isEmpty)
        #expect(scrollView.contentView.bounds.origin == edgeOrigin)
        try webView.scrollWheel(with: #require(horizontalScrollEvent(
            delta: 1,
            phase: .changed
        )))

        #expect(directions == [.next])
        #expect(scrollView.contentView.bounds.origin == edgeOrigin)
        #expect(
            abs(presentation.canvasView.renderingMagnification - fittedMagnification * 2) < 0.001
        )
    }

    @MainActor
    @Test func copyPreservesTheExactSVGSourceRepresentation() throws {
        let fixture = try StaticStyledSVGFixture()
        defer { fixture.cleanUp() }
        let document = try SVGDocumentLoader.loadSynchronously(fixture.url)
        let presentation = SVGPresentationController(document: document, autoplay: false)
        defer { presentation.invalidate() }
        let pasteboard = NSPasteboard(name: .init("oneview-svg-copy-\(UUID().uuidString)"))

        presentation.canvasView.inputSurface.copyContent(to: pasteboard)

        let svgType = NSPasteboard.PasteboardType(UTType.svg.identifier)
        #expect(pasteboard.data(forType: svgType) == document.sourceData)
        #expect(
            presentation.capabilitySnapshot.copyRepresentations == [.svgSource, .file]
        )
    }

    @MainActor
    private func mountedWindow(for presentation: SVGPresentationController) -> NSWindow {
        let window = NSWindow(
            contentRect: CGRect(x: 100, y: 100, width: 420, height: 240),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let host = PresentationPreparationHostView(frame: window.contentView?.bounds ?? .zero)
        host.autoresizingMask = [.width, .height]
        window.contentView = host
        host.mount(.svg(presentation))
        window.orderFrontRegardless()
        return window
    }

    @MainActor
    private func sample(_ presentation: SVGPresentationController) async throws -> SVGTimeSample {
        let value = try await presentation.evaluateInSVGDocument(
            """
            document.getElementById('smil').cx.animVal.value
            """
        )
        return try SVGTimeSample(smilX: #require(value as? NSNumber).doubleValue)
    }

    @MainActor
    private func waitUntil(
        _ description: String,
        timeout: Duration = .seconds(3),
        condition: @escaping @MainActor () async -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while await !condition(), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        if await !condition() {
            Issue.record("Timed out waiting for \(description)")
        }
    }

    private func horizontalScrollEvent(
        delta: Int32,
        phase: CGScrollPhase
    ) -> NSEvent? {
        guard let event = CGEvent(
            scrollWheelEvent2Source: nil,
            units: .pixel,
            wheelCount: 2,
            wheel1: 0,
            wheel2: delta,
            wheel3: 0
        ) else { return nil }
        event.setIntegerValueField(
            .scrollWheelEventScrollPhase,
            value: Int64(phase.rawValue)
        )
        return NSEvent(cgEvent: event)
    }
}

private struct StaticStyledSVGFixture {
    let directory: URL
    let url: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-static-svg-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appendingPathComponent("styled.svg")
        try Data(
            """
            <svg xmlns="http://www.w3.org/2000/svg" width="320" height="180" viewBox="0 0 320 180">
              <style>circle { fill: #0a84ff; }</style>
              <circle cx="160" cy="90" r="64"/>
            </svg>
            """.utf8
        ).write(to: url)
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: directory)
    }
}

private struct RelativeStylesheetSVGFixture {
    let directory: URL
    let url: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-relative-svg-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appendingPathComponent("external-style.svg")
        try Data(
            """
            @keyframes move { from { transform: translateX(0); } to { transform: translateX(120px); } }
            #moving { animation: move 1s linear infinite alternate; }
            """.utf8
        ).write(to: directory.appendingPathComponent("style.css"))
        try Data(
            """
            <?xml version="1.0"?>
            <?xml-stylesheet type="text/css" href="style.css"?>
            <svg xmlns="http://www.w3.org/2000/svg" width="320" height="180" viewBox="0 0 320 180">
              <rect id="moving" x="20" y="60" width="80" height="60" fill="#0a84ff"/>
            </svg>
            """.utf8
        ).write(to: url)
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: directory)
    }
}

private struct SVGTimeSample {
    let smilX: Double
}

struct LiveSVGFixture {
    let directory: URL
    let url: URL

    init(preserveAspectRatio: String? = nil) throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-live-svg-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appendingPathComponent("animated.svg")
        let aspect = preserveAspectRatio.map { " preserveAspectRatio=\"\($0)\"" } ?? ""
        try Data(
            """
            <svg xmlns="http://www.w3.org/2000/svg" width="400" height="200" viewBox="0 0 400 200"\(aspect)>
              <style>
                @keyframes slide { from { transform: translateX(0px); } to { transform: translateX(160px); } }
                #css {
                  animation: slide 0.6s linear infinite alternate;
                  transform-box: fill-box;
                  transform-origin: center;
                }
              </style>
              <circle id="smil" cx="40" cy="60" r="20" fill="#ff375f">
                <animate attributeName="cx" from="40" to="360" dur="0.6s" repeatCount="indefinite"/>
              </circle>
              <rect id="css" x="20" y="120" width="60" height="40" fill="#0a84ff"/>
            </svg>
            """.utf8
        ).write(to: url)
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: directory)
    }
}

private extension SVGPresentationController {
    var capabilitySnapshot: PresentationCapabilities {
        PreparedPresentation.svg(self).capabilities
    }
}
