import AppKit
@testable import OneView
import Testing
@preconcurrency import WebKit

@MainActor
@Suite(.serialized)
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
        #expect(firstView.configuration.preferences !== secondView.configuration.preferences)
        #expect(firstView.configuration.userContentController !== secondView.configuration.userContentController)
        #expect(first.handler.sourceURL.host != second.handler.sourceURL.host)
        #expect(firstView.configuration.defaultWebpagePreferences.allowsContentJavaScript)
        #expect(!secondView.configuration.defaultWebpagePreferences.allowsContentJavaScript)
        #expect(environment.containsRoute(for: first.handler))
        #expect(environment.containsRoute(for: second.handler))

        environment.retire(first.handler)
        #expect(!environment.containsRoute(for: first.handler))
        #expect(environment.containsRoute(for: second.handler))
    }

    @Test func onlyTheOwnedLocalNavigationSkipsWebsiteLookupAndRestoresItOnCancellation() async throws {
        let environment = SVGWebEnvironment()
        let document = try fixture(marker: "lookup")
        defer { document.cleanUp() }
        let first = SVGPresentationController(source: document.source, autoplay: false, webEnvironment: environment)
        let second = SVGPresentationController(source: document.source, autoplay: false, webEnvironment: environment)
        defer {
            first.invalidate()
            second.invalidate()
        }
        let view = first.canvasView.renderingView
        let other = second.canvasView.renderingView
        let isolation = try await SVGWebIsolation.prepare(
            frameProbe: WebKitFrameProbe(),
            deadline: SVGReadinessPolicy.production.navigationDeadline(using: .continuous)
        )
        #expect(view.configuration.preferences.isFraudulentWebsiteWarningEnabled)
        view.navigationDelegate = second
        do {
            try await isolation.loadDocument(first) { _ in
                Issue.record("A different owner was allowed to navigate this view")
            }
            Issue.record("Expected an ownership mismatch")
        } catch PresentationPreparationError.renderingFailed {}

        view.navigationDelegate = first
        do {
            try await isolation.loadDocument(first) { _ in
                #expect(!view.configuration.preferences.isFraudulentWebsiteWarningEnabled)
                #expect(other.configuration.preferences.isFraudulentWebsiteWarningEnabled)
                view.stopLoading()
                throw CancellationError()
            }
            Issue.record("Expected navigation cancellation")
        } catch is CancellationError {}
        #expect(view.configuration.preferences.isFraudulentWebsiteWarningEnabled)
    }

    @Test func offlineSVGBlocksTheSameLoopbackResourceARegularViewCanRead() async throws {
        let document = try fixture(marker: "offline")
        defer { document.cleanUp() }
        let server = try await RuntimeNetworkProbeServer(directory: document.directory)
        defer { server.stop() }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let control = WKWebView(frame: .zero, configuration: configuration)
        defer { control.stopLoading() }
        let presentation = SVGPresentationController(source: document.source, autoplay: false)
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 120, height: 80),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.contentView = presentation.canvasView
        NativeTestApplication.order(window)
        defer {
            presentation.invalidate()
            window.close()
        }
        let probe = WebKitFrameProbe()
        func read(in view: WKWebView) async throws -> String? {
            try await probe.callAsyncJavaScript(
                "try { return await (await fetch(url)).text(); } catch { return 'blocked'; }",
                arguments: ["url": server.url.absoluteString], in: view, timeout: .seconds(5)
            ) as? String
        }
        let reachable = try await read(in: control)
        try #require(reachable == "oneview-network-probe")
        try await presentation.prepare()
        let view = presentation.canvasView.renderingView
        #expect(view.url == presentation.resourceHandler.sourceURL)
        #expect(!view.configuration.websiteDataStore.isPersistent)
        #expect(!view.configuration.preferences.javaScriptCanOpenWindowsAutomatically)
        #expect(view.configuration.preferences.isFraudulentWebsiteWarningEnabled)
        #expect(control.configuration.preferences.isFraudulentWebsiteWarningEnabled)
        let blocked = try await read(in: view)
        #expect(blocked == "blocked")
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
        NativeTestApplication.present(window)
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
}

extension SVGWebEnvironmentTests {
    @Test func firstNavigationHasPriorityAndCannotRestartAnEndedSequence() throws {
        let environment = SVGWebEnvironment()
        let doc = try fixture(marker: "initial")
        defer { doc.cleanUp() }
        let view = environment.makeWebView(frame: .zero, resourceHandler: doc.handler, scriptPolicy: .isolated)
        environment.navigationStarted(in: view, scriptPolicy: .isolated)
        #expect(environment.pendingPageID == nil)
        environment.endSequence()
        environment.navigationFinished(in: view, scriptPolicy: .isolated)
        #expect(environment.pendingPageID == nil)
    }

    @Test func reservationCleanupOnlyAppliesToItsOwnUnusedPage() async throws {
        let budget = PresentationMemoryBudget(maximumRetainedBytes: 1024, maximumTransientBytes: 1024)
        let environment = SVGWebEnvironment(memoryBudget: budget)
        let first = try #require(await environment.anticipateFirstPage(scriptPolicy: .isolated))
        #expect(await environment.reserveFirstPage(scriptPolicy: .isolated) == nil)
        environment.cancelReservation(first)
        #expect(environment.pendingPageID == nil)
        let second = try #require(await environment.anticipateFirstPage(scriptPolicy: .disabled))
        let page = try #require(environment.pendingPageID)
        environment.cancelReservation(first)
        #expect(environment.pendingPageID == page)
        await budget.handleMemoryPressure()
        #expect(environment.pendingPageID == nil)
        let third = try #require(await environment.reserveFirstPage(scriptPolicy: .isolated))
        environment.cancelReservation(second)
        #expect(environment.pendingPageID != nil)
        environment.cancelReservation(third)
        #expect(environment.pendingPageID == nil)
    }

    @Test func anUnfinishedFirstPageDoesNotStartConcurrentLookahead() throws {
        let environment = SVGWebEnvironment()
        let first = try fixture(marker: "abandoned")
        let second = try fixture(marker: "visible")
        defer {
            first.cleanUp()
            second.cleanUp()
        }
        let abandoned = environment.makeWebView(frame: .zero, resourceHandler: first.handler, scriptPolicy: .isolated)
        environment.navigationStarted(in: abandoned, scriptPolicy: .isolated)
        environment.retire(first.handler)
        let view = environment.makeWebView(frame: .zero, resourceHandler: second.handler, scriptPolicy: .isolated)
        defer { environment.retire(second.handler) }
        environment.navigationFinished(in: abandoned, scriptPolicy: .isolated)
        environment.navigationStarted(in: view, scriptPolicy: .isolated)
        #expect(environment.pendingPageID == nil)
        environment.navigationFinished(in: view, scriptPolicy: .isolated)
        #expect(environment.pendingPageID != nil)
    }

    @Test func firstSwitchUsesAFreshPageWithoutUserStateAndReplenishesItOnce() async throws {
        let budget = PresentationMemoryBudget(maximumRetainedBytes: 1024, maximumTransientBytes: 1024)
        let environment = SVGWebEnvironment(memoryBudget: budget)
        let doc = try fixture(marker: "fresh", script: """
          <script>
            window.atStart = [history.length, document.referrer, window.name, navigator.userActivation.isActive,
                              navigator.userActivation.hasBeenActive, localStorage.getItem('saved')].join('|');
            window.name = 'old';
            localStorage.setItem('saved', 'old');
          </script>
        """)
        defer { doc.cleanUp() }
        let host = PresentationPreparationHostView(frame: CGRect(x: 0, y: 0, width: 120, height: 80))
        let window = NSWindow(contentRect: host.bounds, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        NativeTestApplication.present(window)
        defer {
            host.mount(nil)
            window.orderOut(nil)
        }

        let reservation = try #require(await environment.anticipateFirstPage(scriptPolicy: .isolated))
        var reservedID = environment.pendingPageID
        try #require(reservedID != nil)
        for index in 1 ... 3 {
            let controller = SVGPresentationController(source: doc.source, autoplay: false, webEnvironment: environment)
            defer { controller.invalidate() }
            let view = controller.canvasView.renderingView
            if let reservedID {
                #expect(ObjectIdentifier(view) == reservedID)
                #expect(environment.pendingPageID == nil)
            }
            host.mount(.svg(controller))
            try await controller.prepare()
            let start = try await controller.evaluateInSVGDocument("window.atStart")
            #expect(start as? String == "1|||false|false|")
            #expect(!view.canGoBack && !view.canGoForward)
            #expect(view.url == controller.resourceHandler.sourceURL)
            #expect(view.configuration.preferences.isFraudulentWebsiteWarningEnabled)
            let prepared: ObjectIdentifier = try #require(environment.pendingPageID)
            environment.cancelReservation(reservation)
            #expect(environment.pendingPageID == prepared)
            #expect(prepared != ObjectIdentifier(view))
            reservedID = prepared
            if index == 3 {
                await budget.handleMemoryPressure()
                #expect(environment.pendingPageID == nil)
                #expect(environment.containsRoute(for: controller.resourceHandler))
                #expect(try await controller.evaluateInSVGDocument("window.name") as? String == "old")
            }
        }
    }

    @Test func lookaheadCannotCrossWindowsPoliciesOrRecoveries() {
        let first = SVGWebViewLookahead()
        let second = SVGWebViewLookahead()
        let view = WKWebView()
        let next = WKWebView()
        first.recordNavigation(in: view, policy: .disabled) { WKWebView() }
        #expect(first.take(matching: .disabled) != nil)
        first.recordNavigation(in: view, policy: .disabled) { WKWebView() }
        #expect(first.pendingPageID == nil)
        first.recordNavigation(in: next, policy: .disabled) { WKWebView() }
        #expect(first.pendingPageID != nil)
        second.recordNavigation(in: view, policy: .isolated) { WKWebView() }
        #expect(first.pendingPageID == nil)
        #expect(second.pendingPageID != nil)
        #expect(second.take(matching: .disabled) == nil)
        #expect(second.take(matching: .isolated) == nil)
        second.recordNavigation(in: next, policy: .isolated) { WKWebView() }
        #expect(second.pendingPageID != nil)
        second.reset()
        #expect(second.pendingPageID == nil)
    }

    @Test func idleLookaheadReleasesOnlyTheUnclaimedPage() async throws {
        let sequence = SVGWebViewLookahead(idleLimit: .milliseconds(100))
        let first = WKWebView()
        sequence.recordNavigation(in: first, policy: .isolated) { WKWebView() }
        try #require(sequence.pendingPageID != nil)
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while sequence.pendingPageID != nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(sequence.pendingPageID == nil)
    }
}

private extension SVGWebEnvironmentTests {
    func fixture(marker: String, script: String = "") throws -> SVGEnvironmentFixture {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-svg-environment-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let documentURL = directory.appendingPathComponent("document.svg")
        let source = Data(
            """
            <svg xmlns="http://www.w3.org/2000/svg" width="120" height="80">
              \(script)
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
