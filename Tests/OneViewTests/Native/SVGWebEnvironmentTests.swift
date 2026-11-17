import AppKit
@testable import OneView
import Testing

@MainActor
struct SVGWebEnvironmentTests {
    @Test func presentationsReuseOneEphemeralProcessStoreAcrossUniqueOrigins() throws {
        let memoryBudget = PresentationMemoryBudget(
            maximumRetainedBytes: 1024,
            maximumTransientBytes: 1024
        )
        let environment = SVGWebEnvironment(memoryBudget: memoryBudget)
        let first = try fixture(marker: "first")
        let second = try fixture(marker: "second")
        defer {
            environment.retire(first.handler)
            environment.retire(second.handler)
            first.cleanUp()
            second.cleanUp()
        }
        let firstView = environment.makeWebView(
            frame: .zero,
            resourceHandler: first.handler,
            scriptPolicy: .isolated
        )
        let secondView = environment.makeWebView(
            frame: .zero,
            resourceHandler: second.handler,
            scriptPolicy: .disabled
        )

        #expect(firstView.configuration.websiteDataStore === secondView.configuration.websiteDataStore)
        #expect(firstView.configuration.userContentController !== secondView.configuration.userContentController)
        #expect(first.handler.presentationURL.host != second.handler.presentationURL.host)
        #expect(firstView.configuration.defaultWebpagePreferences.allowsContentJavaScript)
        #expect(!secondView.configuration.defaultWebpagePreferences.allowsContentJavaScript)
        #expect(environment.containsRoute(for: first.handler))
        #expect(environment.containsRoute(for: second.handler))

        environment.retire(first.handler)
        #expect(!environment.containsRoute(for: first.handler))
        #expect(environment.containsRoute(for: second.handler))
    }

    @Test func uniqueDocumentOriginsDoNotShareWebsiteState() async throws {
        let environment = SVGWebEnvironment()
        let firstFixture = try fixture(marker: "first-origin")
        let secondFixture = try fixture(marker: "second-origin")
        let host = PresentationPreparationHostView(
            frame: CGRect(x: 0, y: 0, width: 240, height: 160)
        )
        let window = NSWindow(
            contentRect: host.bounds,
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = host
        NativeEvidenceApplication.present(window)
        defer {
            host.mount(nil)
            window.orderOut(nil)
            firstFixture.cleanUp()
            secondFixture.cleanUp()
        }

        let first = SVGPresentationController(
            source: firstFixture.source,
            autoplay: false,
            webEnvironment: environment
        )
        host.mount(.svg(first))
        try await first.prepare()
        let stored = try await first.evaluateInSVGDocument(
            "localStorage.setItem('oneview-owner', 'first'); localStorage.getItem('oneview-owner')"
        )
        #expect(stored as? String == "first")
        first.invalidate()

        let second = SVGPresentationController(
            source: secondFixture.source,
            autoplay: false,
            webEnvironment: environment
        )
        host.mount(.svg(second))
        try await second.prepare()
        let isolated = try await second.evaluateInSVGDocument(
            "localStorage.getItem('oneview-owner')"
        )
        #expect(isolated == nil || isolated is NSNull)
        second.invalidate()
    }

    @Test func preparationHostKeepsOnlyTheCanvasBeingHandedOff() throws {
        let document = try fixture(marker: "handoff")
        defer { document.cleanUp() }
        let presentation = SVGPresentationController(source: document.source, autoplay: false)
        defer { presentation.invalidate() }
        let host = PresentationPreparationHostView(frame: NSRect(x: 0, y: 0, width: 120, height: 80))
        host.mount(.svg(presentation))
        host.unmount(preserving: .svg(presentation))
        #expect(presentation.canvasView.superview === host)
        host.unmount(preserving: nil)
        #expect(presentation.canvasView.superview == nil)
    }

    @Test func memoryPressureReplacesTheStoreOnTheNextDocument() async throws {
        let budget = PresentationMemoryBudget(maximumRetainedBytes: 1024, maximumTransientBytes: 1024)
        let environment = SVGWebEnvironment(memoryBudget: budget)
        let first = try fixture(marker: "first")
        let next = try fixture(marker: "next")
        defer {
            environment.retire(first.handler)
            environment.retire(next.handler)
            first.cleanUp()
            next.cleanUp()
        }
        let activeView = environment.makeWebView(frame: .zero, resourceHandler: first.handler, scriptPolicy: .isolated)
        let originalStore = activeView.configuration.websiteDataStore
        await environment.prepareForUse()
        await budget.handleMemoryPressure()

        let nextView = environment.makeWebView(frame: .zero, resourceHandler: next.handler, scriptPolicy: .isolated)
        #expect(activeView.configuration.websiteDataStore === originalStore)
        #expect(nextView.configuration.websiteDataStore !== originalStore)
        #expect(environment.containsRoute(for: first.handler))
    }

    private func fixture(marker: String) throws -> SVGEnvironmentFixture {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-svg-environment-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let documentURL = directory.appendingPathComponent("document.svg")
        let source = Data(
            """
            <svg xmlns="http://www.w3.org/2000/svg" width="120" height="80">
              <rect id="\(marker)" width="120" height="80"/>
            </svg>
            """.utf8
        )
        try source.write(to: documentURL)
        let prepared = try SVGPreparedSourceLoader.loadSynchronously(documentURL)
        return SVGEnvironmentFixture(
            directory: directory,
            source: prepared,
            handler: SVGResourceSchemeHandler(source: prepared)
        )
    }
}

private struct SVGEnvironmentFixture {
    let directory: URL
    let source: SVGPreparedSource
    let handler: SVGResourceSchemeHandler

    func cleanUp() {
        try? FileManager.default.removeItem(at: directory)
    }
}
