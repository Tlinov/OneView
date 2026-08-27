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

        try await assertWindowMorphTracksTheLiveViewport(presentation)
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
    func assertWindowMorphTracksTheLiveViewport(
        _ presentation: SVGPresentationController
    ) async throws {
        presentation.canvasView.autoresizingMask = []
        presentation.canvasView.frame.size = CGSize(width: 200, height: 100)
        presentation.canvasView.layoutSubtreeIfNeeded()
        presentation.canvasView.imageCanvasWindowTargetDidChange(isActive: true)
        try await waitUntil("SVG morph stretch") {
            guard let state = try? await documentViewportState(of: presentation) else {
                return false
            }
            return state.aspectRatio == "none"
                && state.hasMorphStyle
                && state.rootMatchesViewport
        }

        presentation.canvasView.frame.size = CGSize(width: 400, height: 200)
        presentation.canvasView.layoutSubtreeIfNeeded()
        presentation.canvasView.imageCanvasWindowTargetDidChange(isActive: false)
        try await waitUntil("authored aspect ratio restoration") {
            guard let state = try? await documentViewportState(of: presentation) else {
                return false
            }
            return state.aspectRatio == "xMidYMid meet"
                && !state.hasMorphStyle
                && state.rootMatchesViewport
        }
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
                hasMorphStyle: Boolean(window.__oneviewMorphStyle),
                rootWidth: bounds.width,
                rootHeight: bounds.height,
                viewportWidth: window.innerWidth,
                viewportHeight: window.innerHeight
              };
            })()
            """
        )
        let payload = try #require(value as? [String: Any])
        return try SVGDocumentViewportState(
            aspectRatio: payload["aspectRatio"] as? String,
            hasMorphStyle: #require(payload["hasMorphStyle"] as? Bool),
            rootWidth: #require(payload["rootWidth"] as? NSNumber).doubleValue,
            rootHeight: #require(payload["rootHeight"] as? NSNumber).doubleValue,
            viewportWidth: #require(payload["viewportWidth"] as? NSNumber).doubleValue,
            viewportHeight: #require(payload["viewportHeight"] as? NSNumber).doubleValue
        )
    }
}

private struct SVGDocumentViewportState {
    let aspectRatio: String?
    let hasMorphStyle: Bool
    let rootWidth: Double
    let rootHeight: Double
    let viewportWidth: Double
    let viewportHeight: Double

    var rootMatchesViewport: Bool {
        abs(rootWidth - viewportWidth) < 0.01
            && abs(rootHeight - viewportHeight) < 0.01
    }
}
