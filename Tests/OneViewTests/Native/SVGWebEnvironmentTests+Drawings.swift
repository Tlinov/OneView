import AppKit
@testable import OneView
import Testing
@preconcurrency import WebKit

extension SVGWebEnvironmentTests {
    @Test func drawingHandoffReplacesOriginDOMScaleAndViewportScriptTogether() async throws {
        let first = try fixture(marker: "earlier")
        let second = try fixture(marker: "later")
        defer {
            first.cleanUp()
            second.cleanUp()
        }
        let environment = SVGWebEnvironment()
        let stage = DrawingStage()
        defer { stage.close() }
        var previous: SVGPresentationController? = SVGPresentationController(
            source: first.source, autoplay: false, webEnvironment: environment
        )
        let view = try #require(previous?.canvasView.renderingView)
        let oldCanvas = try #require(previous?.canvasView)
        let route = try #require(previous?.resourceHandler)
        try await stage.prepare(#require(previous))
        oldCanvas.imageCanvasSetMagnification(2, centeredAt: .zero)
        #expect(view.magnification == 2)
        let visible = try await stage.takePartner(first.source, in: environment)
        defer { visible.invalidate() }
        previous?.invalidate()
        previous = nil
        #expect(!environment.containsRoute(for: route))
        try #require(environment.pendingPageID == ObjectIdentifier(view))
        let replacement = SVGPresentationController(source: second.source, autoplay: false, webEnvironment: environment)
        defer { replacement.invalidate() }
        try #require(view === replacement.canvasView.renderingView)
        #expect(view.alphaValue == 0)
        #expect(view.magnification == 1)
        oldCanvas.frame.size = CGSize(width: 350, height: 200)
        oldCanvas.imageCanvasSetMagnification(3, centeredAt: .zero)
        #expect(view.frame.size == CGSize(width: 120, height: 80))
        #expect(view.magnification == 1)
        try await stage.prepare(replacement)
        #expect(view.alphaValue == 1)
        #expect(view.configuration.userContentController.userScripts.count == 1)
        #expect(view.url == replacement.resourceHandler.sourceURL)
        #expect(view.url?.host != route.sourceURL.host)
        #expect(view.backForwardList.currentItem == nil)
        #expect(!view.canGoBack && !view.canGoForward)
        let state = try await replacement.evaluateInSVGDocument("""
        [document.querySelector('rect').id, document.referrer, window.name, document.contentType,
         Number.isFinite(window.__oneviewDrawingLoaded)].join('|')
        """)
        #expect(state as? String == "later|||image/svg+xml|true")
        replacement.invalidate()
        #expect(environment.pendingPageID == nil)
    }

    @Test func dataDocumentRequiresContentPaintAtOrAfterItsOwnLoad() async throws {
        let document = try fixture(marker: "paint")
        defer { document.cleanUp() }
        let stage = DrawingStage()
        defer { stage.close() }
        let controller = SVGPresentationController(source: document.source, autoplay: false)
        defer { controller.invalidate() }
        try await stage.prepare(controller)
        let view = controller.canvasView.renderingView
        let probe = WebKitFrameProbe(javaScriptStarter: { view, script, completion in
            // Run the real inspection with deterministic timing, including a
            // valid zero, a missing event and paint of an earlier layout.
            let inspection = """
            (() => {
              const performance = {
                getEntriesByType: () => [],
                getEntriesByName: () => [{startTime: 3}]
              };
              return \(script);
            })()
            """
            view.evaluateJavaScript(inspection) { value, error in
                if let error { completion(.failure(error)) } else { completion(.success(value)) }
            }
        })
        let bridge = SVGRuntimeBridge(
            webView: view, frameProbe: probe, scriptPolicy: .isolated,
            source: document.source, hasCachedOpeningImage: false
        )
        for (marker, valid) in [("undefined", false), ("4", false), ("3", true), ("0", true)] {
            _ = try await controller.evaluateInSVGDocument("window.__oneviewDrawingLoaded = \(marker)")
            let state = try await bridge.state(
                deadline: SVGReadinessPolicy.production.documentReadyDeadline(using: .continuous)
            )
            #expect((state.paintedViewport != nil) == valid)
        }
    }

    @Test func earlyInspectionCannotRunAgainstTheRetiredDocument() async throws {
        let first = try fixture(marker: "earlier")
        let second = try fixture(marker: "later")
        defer {
            first.cleanUp()
            second.cleanUp()
        }
        let stage = DrawingStage()
        defer { stage.close() }
        let environment = SVGWebEnvironment()
        let retired = try await stage.retire(first.source, in: environment)
        let next = SVGPresentationController(source: second.source, autoplay: false, webEnvironment: environment)
        defer { next.invalidate() }
        try #require(next.canvasView.renderingView === retired)
        stage.host.mount(.svg(next))
        let marker = try await next.evaluateInSVGDocument("document.querySelector('rect').id")
        #expect(marker as? String == "later")
        #expect(retired.url == next.resourceHandler.sourceURL)
        #expect(retired.alphaValue == 1)
    }

    @Test func drawingReuseDoesNotCrossAPolicyOrScriptBoundary() async throws {
        let document = try fixture(marker: "drawing")
        let active = try fixture(marker: "script", script: "<script>window.marker = 'active'</script>")
        defer {
            document.cleanUp()
            active.cleanUp()
        }
        let stage = DrawingStage()
        defer { stage.close() }
        for policy in [SVGScriptPolicy.isolated, .disabled] {
            let environment = SVGWebEnvironment()
            let retired = try await stage.retire(document.source, in: environment)
            try #require(environment.pendingPageID == ObjectIdentifier(retired))
            let next = SVGPresentationController(
                source: policy == .isolated ? active.source : document.source, autoplay: false,
                scriptPolicy: policy, webEnvironment: environment
            )
            defer { next.invalidate() }
            #expect(next.canvasView.renderingView !== retired)
            try await stage.prepare(next)
            if policy == .isolated {
                let value = try await next.evaluateInSVGDocument("window.marker")
                #expect(value as? String == "active")
                let marker = try await next.evaluateInSVGDocument("typeof window.__oneviewDrawingLoaded")
                #expect(marker as? String == "undefined")
            }
        }
    }

    @Test func retainedControllerAndEndedSequencePreventTransfer() async throws {
        let document = try fixture(marker: "held")
        defer { document.cleanUp() }
        let stage = DrawingStage()
        defer { stage.close() }
        let environment = SVGWebEnvironment()
        let first = SVGPresentationController(source: document.source, autoplay: false, webEnvironment: environment)
        try await stage.prepare(first)
        let visible = try await stage.takePartner(document.source, in: environment)
        defer { visible.invalidate() }
        first.invalidate()
        #expect(environment.pendingPageID == ObjectIdentifier(first.canvasView.renderingView))
        let next = SVGPresentationController(source: document.source, autoplay: false, webEnvironment: environment)
        defer { next.invalidate() }
        #expect(next.canvasView.renderingView !== first.canvasView.renderingView)
        await #expect(throws: CancellationError.self) { _ = try await first.evaluateInSVGDocument("document.title") }
        try await stage.prepare(next)
        environment.endSequence()
        next.invalidate()
        #expect(environment.pendingPageID == nil)
    }

    @Test func pressureDiscardsTheRetiredDrawingAndUnpreparedViewsNeverReturn() async throws {
        let document = try fixture(marker: "pressure")
        defer { document.cleanUp() }
        let stage = DrawingStage()
        defer { stage.close() }
        let budget = PresentationMemoryBudget(maximumRetainedBytes: 1024, maximumTransientBytes: 1024)
        let environment = SVGWebEnvironment(memoryBudget: budget)
        let retired = try await stage.retire(document.source, in: environment)
        #expect(environment.pendingPageID == ObjectIdentifier(retired))
        await budget.handleMemoryPressure()
        #expect(environment.pendingPageID == nil)
        let cancelled = SVGPresentationController(source: document.source, autoplay: false, webEnvironment: environment)
        #expect(cancelled.canvasView.renderingView !== retired)
        cancelled.invalidate()
        #expect(environment.pendingPageID == nil)
    }
}

@MainActor
private struct DrawingStage {
    let host = PresentationPreparationHostView(frame: CGRect(x: 0, y: 0, width: 120, height: 80))
    let window: NSWindow

    init() {
        window = NSWindow(contentRect: host.bounds, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        NativeTestApplication.present(window)
    }

    func close() {
        host.mount(nil)
        window.orderOut(nil)
    }

    func prepare(_ presentation: SVGPresentationController) async throws {
        host.mount(.svg(presentation))
        try await presentation.prepare()
    }

    func takePartner(
        _ source: SVGPreparedSource,
        in environment: SVGWebEnvironment
    ) async throws -> SVGPresentationController {
        let spare = try #require(environment.pendingPageID)
        let controller = SVGPresentationController(source: source, autoplay: false, webEnvironment: environment)
        #expect(ObjectIdentifier(controller.canvasView.renderingView) == spare)
        try await prepare(controller)
        #expect(environment.pendingPageID == nil)
        return controller
    }

    func retire(_ source: SVGPreparedSource, in environment: SVGWebEnvironment) async throws -> WKWebView {
        let controller = SVGPresentationController(source: source, autoplay: false, webEnvironment: environment)
        try await prepare(controller)
        let visible = try await takePartner(source, in: environment)
        defer { visible.invalidate() }
        controller.invalidate()
        return controller.canvasView.renderingView
    }
}
