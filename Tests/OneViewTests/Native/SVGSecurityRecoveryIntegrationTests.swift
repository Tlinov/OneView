import AppKit
import Foundation
@testable import OneView
import Testing
@preconcurrency import WebKit

/// Runs in its own native-test process because the court deliberately leaves a
/// WebContent process executing an infinite authored script.
@Suite(.serialized)
struct SVGUnresponsiveScriptIntegrationTests {
    @MainActor
    @Test func infiniteAuthoredScriptCannotBlockTheNextDocument() async throws {
        let hostile = try InfiniteScriptSVGFixture()
        let replacement = try ScriptedSVGFixture()
        let environment = SVGWebEnvironment()
        defer {
            hostile.cleanUp()
            replacement.cleanUp()
        }

        let acceptedSource = try SVGPreparedSourceLoader.loadSynchronously(hostile.url)
        let acceptedData = acceptedSource.sourceData
        let acceptedHash = acceptedSource.contentHash
        let policy = SVGReadinessPolicy(
            navigationTimeout: .seconds(4),
            firstFrameTimeout: .milliseconds(300),
            zoomTimeout: .milliseconds(50),
            rollbackTimeout: .milliseconds(50)
        )
        let presentation = SVGPresentationController(
            source: acceptedSource,
            autoplay: false,
            webEnvironment: environment,
            readinessPolicy: policy
        )
        let window = mountedSVGWindow(for: presentation)

        try await presentation.prepare()
        #expect(
            try await presentation.evaluateInSVGDocument(
                "document.documentElement.getAttribute('data-court')"
            ) as? String == "scheduled"
        )

        // Replacing the path after admission must not replace the live bytes.
        // The admitted script starts from the captured bytes, while the app's
        // MainActor and the next WebContent process remain responsive.
        try hostile.replaceDocumentOnDisk()
        let clock = ContinuousClock()
        let hostWakeStarted = clock.now
        try await Task.sleep(for: .milliseconds(1100))
        #expect(hostWakeStarted.duration(to: clock.now) < .milliseconds(1600))
        #expect(presentation.source.sourceData == acceptedData)
        #expect(presentation.source.contentHash == acceptedHash)

        let retirementStarted = clock.now
        presentation.invalidate()
        #expect(retirementStarted.duration(to: clock.now) < .milliseconds(500))
        window.orderOut(nil)
        HostileWebKitCourtQuarantine.shared.retainUntilProcessExit(window)

        try await proveNextDocument(replacement, in: environment)
    }

    @MainActor
    private func proveNextDocument(
        _ replacement: ScriptedSVGFixture,
        in environment: SVGWebEnvironment
    ) async throws {
        let next = try SVGPresentationController(
            source: SVGPreparedSourceLoader.loadSynchronously(replacement.url),
            autoplay: false,
            webEnvironment: environment
        )
        let nextWindow = mountedSVGWindow(for: next)
        defer {
            next.invalidate()
            nextWindow.orderOut(nil)
            nextWindow.close()
        }

        let clock = ContinuousClock()
        let nextStarted = clock.now
        try await next.prepare()
        #expect(nextStarted.duration(to: clock.now) < .seconds(5))
        let scriptResult = try await next.evaluateInSVGDocument(
            "document.documentElement.getAttribute('data-script')"
        )
        let nextState = try await next.runtimeState()
        #expect(scriptResult as? String == "executed")
        guard nextState.ready else {
            throw SVGScriptContainmentCourtError.nextDocumentWasNotReady
        }
    }
}

@Suite(.serialized)
struct SVGSourceRecoveryIntegrationTests {
    @MainActor
    @Test func webContentRecoveryReloadsTheAcceptedBytesAfterThePathChanges() async throws {
        let fixture = try ExactSourceSVGFixture()
        defer { fixture.cleanUp() }
        let source = try SVGPreparedSourceLoader.loadSynchronously(fixture.url)
        let acceptedData = source.sourceData
        let acceptedHash = source.contentHash
        let presentation = SVGPresentationController(source: source, autoplay: false)
        let window = mountedSVGWindow(for: presentation)
        defer {
            presentation.invalidate()
            window.orderOut(nil)
            window.close()
        }

        try await presentation.prepare()
        _ = try await presentation.evaluateInSVGDocument(
            "document.documentElement.setAttribute('data-recovery-court', 'stale')"
        )
        try fixture.replaceDocumentOnDisk()

        presentation.webViewWebContentProcessDidTerminate(WKWebView())
        try await waitForSVGCondition("accepted SVG bytes to reload") {
            guard let value = try? await presentation.evaluateInSVGDocument(
                """
                (() => ({
                  prepared: Boolean(document.getElementById('prepared')),
                  replacement: Boolean(document.getElementById('replacement')),
                  marker: document.documentElement.getAttribute('data-recovery-court')
                }))()
                """
            ), let payload = value as? [String: Any] else { return false }
            return payload["prepared"] as? Bool == true
                && payload["replacement"] as? Bool == false
                && (payload["marker"] == nil || payload["marker"] is NSNull)
        }

        #expect(presentation.source.sourceData == acceptedData)
        #expect(presentation.source.contentHash == acceptedHash)
        #expect(try Data(contentsOf: fixture.url) != acceptedData)
    }
}

private enum SVGScriptContainmentCourtError: Error {
    case nextDocumentWasNotReady
}

@MainActor
private final class HostileWebKitCourtQuarantine {
    static let shared = HostileWebKitCourtQuarantine()
    private var windows: [NSWindow] = []

    /// WebKit can crash its host while releasing a view whose content process
    /// still runs the deliberate infinite loop. This suite owns a separate
    /// process, so it keeps only that hostile window alive until process exit.
    func retainUntilProcessExit(_ window: NSWindow) {
        windows.append(window)
    }
}

@MainActor
private func mountedSVGWindow(for presentation: SVGPresentationController) -> NSWindow {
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
private func waitForSVGCondition(
    _ description: String,
    timeout: Duration = .seconds(5),
    condition: @escaping @MainActor () async -> Bool
) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while await !condition(), clock.now < deadline {
        try await Task.sleep(for: .milliseconds(20))
    }
    #expect(await condition(), "Timed out waiting for \(description)")
}

private struct InfiniteScriptSVGFixture {
    let directory: URL
    let url: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-infinite-svg-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appendingPathComponent("infinite.svg")
        try Data(Self.hostileSource.utf8).write(to: url, options: .atomic)
    }

    func replaceDocumentOnDisk() throws {
        try Data(Self.replacementSource.utf8).write(to: url, options: .atomic)
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: directory)
    }

    private static let hostileSource = """
    <?xml version="1.0" encoding="UTF-8"?>
    <svg xmlns="http://www.w3.org/2000/svg" width="320" height="180" viewBox="0 0 320 180">
      <rect width="320" height="180" fill="#0a141e"/>
      <script><![CDATA[
        document.documentElement.setAttribute('data-court', 'scheduled');
        setTimeout(() => {
          document.documentElement.setAttribute('data-court', 'running');
          while (true) {}
        }, 800);
      ]]></script>
    </svg>
    """

    private static let replacementSource = """
    <?xml version="1.0" encoding="UTF-8"?>
    <svg xmlns="http://www.w3.org/2000/svg" width="320" height="180">
      <rect id="disk-replacement" width="320" height="180" fill="#ffffff"/>
    </svg>
    """
}
