import AppKit
import Foundation
@testable import OneView
import Testing
import UniformTypeIdentifiers
@preconcurrency import WebKit

extension SVGPresentationIntegrationTests {
    @MainActor
    @Test func directDocumentPreservesForeignObjectRelativeCSSAndAuthoredScript() async throws {
        let fixture = try AuthoredContentSVGFixture()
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
            """
            (() => ({
              root: document.documentElement.localName,
              protocol: window.location.protocol,
              foreignObject: Boolean(document.querySelector('foreignObject')),
              labelColor: getComputedStyle(document.getElementById('label')).color,
              script: document.documentElement.getAttribute('data-script')
            }))()
            """
        )
        let payload = try #require(value as? [String: Any])
        #expect(payload["root"] as? String == "svg")
        #expect(payload["protocol"] as? String == "oneview-svg:")
        #expect(payload["foreignObject"] as? Bool == true)
        #expect(payload["labelColor"] as? String == "rgb(17, 101, 203)")
        #expect(payload["script"] as? String == "executed")
    }

    @MainActor
    @Test func legacyNamespacedLinkReceivesNativePointerInteraction() async throws {
        let fixture = try LegacyLinkSVGFixture()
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

        #expect(presentation.capabilitySnapshot.interaction == .interactiveDocument)
        #expect(presentation.canvasView.inputSurface.isHidden)
        let target = presentation.canvasView.hitTest(
            CGPoint(
                x: presentation.canvasView.bounds.midX,
                y: presentation.canvasView.bounds.midY
            )
        )
        #expect(
            target === presentation.canvasView.renderingView
                || target?.isDescendant(of: presentation.canvasView.renderingView) == true
        )

        presentation.canvasView.frame.size = CGSize(width: 800, height: 400)
        presentation.canvasView.layoutSubtreeIfNeeded()
        #expect(presentation.canvasView.inputSurface.isHidden)
        #expect(
            presentation.canvasView.hitTest(
                CGPoint(
                    x: presentation.canvasView.bounds.midX,
                    y: presentation.canvasView.bounds.midY
                )
            ) === presentation.canvasView.renderingView
                || presentation.canvasView.hitTest(
                    CGPoint(
                        x: presentation.canvasView.bounds.midX,
                        y: presentation.canvasView.bounds.midY
                    )
                )?.isDescendant(of: presentation.canvasView.renderingView) == true
        )
    }

    @MainActor
    @Test func scriptPolicyControlsAuthoredScriptsWithoutRemovingSVGAnimation() async throws {
        let fixture = try ScriptedSVGFixture()
        defer { fixture.cleanUp() }
        let document = try SVGPreparedSourceLoader.loadSynchronously(fixture.url)
        #expect(document.hasAuthoredScript)

        let disabled = SVGPresentationController(
            source: document,
            autoplay: false,
            scriptPolicy: .disabled
        )
        let disabledWindow = mountedWindow(for: disabled)
        defer {
            disabled.invalidate()
            disabledWindow.orderOut(nil)
        }
        try await disabled.prepare()
        let disabledScriptResult = try await disabled.evaluateInSVGDocument(
            "document.documentElement.getAttribute('data-script')"
        )

        #expect(disabledScriptResult == nil || disabledScriptResult is NSNull)
        #expect(disabled.hasAnimation)
        #expect(disabled.capabilitySnapshot.playback == .authored)
        #expect(disabled.capabilitySnapshot.interaction == .media)
        #expect(!disabled.canvasView.inputSurface.isHidden)

        disabled.invalidate()
        disabledWindow.orderOut(nil)
        let isolated = SVGPresentationController(
            source: document,
            autoplay: false,
            scriptPolicy: .isolated
        )
        let isolatedWindow = mountedWindow(for: isolated)
        defer {
            isolated.invalidate()
            isolatedWindow.orderOut(nil)
        }
        try await isolated.prepare()
        let isolatedScriptResult = try await isolated.evaluateInSVGDocument(
            "document.documentElement.getAttribute('data-script')"
        )
        let liveScriptElement = try await isolated.evaluateInSVGDocument(
            "document.querySelector('script')"
        )

        #expect(isolatedScriptResult as? String == "executed")
        #expect(liveScriptElement == nil || liveScriptElement is NSNull)
        #expect(isolated.hasAnimation)
        #expect(isolated.capabilitySnapshot.playback == .authored)
        #expect(isolated.capabilitySnapshot.interaction == .interactiveDocument)
        #expect(isolated.canvasView.inputSurface.isHidden)
        try await assertInteractiveScriptAndNativeHitTarget(
            in: isolated,
            window: isolatedWindow
        )
    }

    @MainActor
    @Test(arguments: ["paint", "empty", "hidden", "suspended"])
    func firstPaintObservationNeverSubstitutesAFrameTickForPaint(_ mode: String) async throws {
        // Drive the ordering explicitly, including the case where the window stops getting display events.
        let script = """
        const document = new EventTarget();
        document.hidden = mode === 'hidden';
        let painted = false, watching = false, inspections = 0;
        const inspect = () => ({paintPending: !painted, valid: painted, count: ++inspections});
        class PerformanceObserver {
          static supportedEntryTypes = ['paint'];
          constructor(callback) { this.callback = callback; }
          observe() {
            watching = true;
            if (mode === 'paint') queueMicrotask(() => {
              painted = true;
              this.callback({getEntriesByName: name => name === 'first-contentful-paint' ? [{}] : []});
            });
          }
          disconnect() { watching = false; }
        }
        const window = {PerformanceObserver};
        const requestAnimationFrame = callback => { if (mode === 'empty') queueMicrotask(callback); };
        const cancelAnimationFrame = () => {};
        const receipt = await (async () => {
          \(SVGRuntimeBridge.inspectInitialPaint)
        })();
        return [receipt.valid, watching, receipt.count];
        """
        let result = try await WebKitFrameProbe().callAsyncJavaScript(
            script, arguments: ["mode": mode], in: WKWebView(), timeout: .seconds(4)
        )
        let facts = try #require(result as? [NSNumber])
        #expect(facts == [NSNumber(value: mode == "paint"), false, NSNumber(value: mode == "hidden" ? 1 : 2)])
    }

    @MainActor
    @Test(arguments: [(false, 320, 1.0), (true, 320, 1.0), (true, 160, 1.0), (true, 320, 2.0)])
    func firstFrameReusesOnlyMatchingDocumentPaint(hasPaint: Bool, rootWidth: Int, reportedScale: Double) async throws {
        let fixture = try StaticStyledSVGFixture()
        defer { fixture.cleanUp() }
        var snapshotCount = 0
        var frameCount = 0
        let probe = WebKitFrameProbe(
            snapshotStarter: { webView, _, completion in
                snapshotCount += 1
                completion(.success(NSImage(size: webView.bounds.size)))
            },
            asyncJavaScriptStarter: { webView, script, _, completion in
                guard script.contains("first-contentful-paint") else {
                    frameCount += 1
                    completion(.success([
                        "width": webView.bounds.width, "height": webView.bounds.height,
                        "rootWidth": 320, "rootHeight": 180, "scale": webView.magnification,
                    ]))
                    return
                }
                var state: [String: Any] = ["ready": true, "hasAnimation": false, "hasInteraction": false]
                if hasPaint {
                    state["paintedViewport"] = [
                        "width": webView.bounds.width, "height": webView.bounds.height,
                        "scale": reportedScale,
                        "rootWidth": rootWidth, "rootHeight": 180,
                    ]
                }
                completion(.success(state))
            }
        )
        let policy = SVGReadinessPolicy(
            navigationTimeout: .seconds(2),
            documentReadyTimeout: .seconds(2)
        )
        let presentation = try SVGPresentationController(
            source: SVGPreparedSourceLoader.loadSynchronously(fixture.url),
            autoplay: false,
            frameProbe: probe,
            readinessPolicy: policy
        )
        let window = mountedWindow(for: presentation)
        defer {
            presentation.invalidate()
            window.orderOut(nil)
        }
        let clock = ContinuousClock()
        let started = clock.now

        try await presentation.prepare()
        let additionalFrames = hasPaint && rootWidth == 320 && reportedScale == 1 ? 0 : 1
        #expect(snapshotCount == additionalFrames)
        #expect(frameCount == additionalFrames)
        #expect(presentation.canvasView.subviews.compactMap { $0 as? NSImageView }.isEmpty)
        #expect(started.duration(to: clock.now) < .seconds(3))
    }

    @MainActor
    @Test func vectorZoomAppliesOneCanvasAndDirectWebKitScaleWithoutALayerTransform() async throws {
        let fixture = try LiveSVGFixture()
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

        let scrollView = ImageCanvasScrollView(frame: presentation.canvasView.bounds)
        scrollView.contentScalingMode = .documentResize
        scrollView.documentView = presentation.canvasView
        scrollView.updateImagePointSize(presentation.source.sourceGeometry.size)
        scrollView.layoutSubtreeIfNeeded()
        scrollView.fitImage()
        let fittedMagnification = scrollView.presentationMagnification

        scrollView.changeMagnification(by: 1.5)

        let expectedMagnification = fittedMagnification * 1.5
        let canvas = presentation.canvasView
        let nativeDrawable = CGRect(
            origin: canvas.bounds.origin,
            size: CGSize(width: ceil(canvas.bounds.width), height: ceil(canvas.bounds.height))
        )
        #expect(canvas.renderingView.frame == nativeDrawable)
        #expect(canvas.inputSurface.frame == canvas.bounds)
        #expect(canvas.nativeSurfaceGeometry.visibleFrame == canvas.bounds)
        #expect(canvas.layer?.masksToBounds == true)
        let enlargedEdge = CGPoint(
            x: presentation.canvasView.bounds.maxX - 1,
            y: presentation.canvasView.bounds.midY
        )
        #expect(presentation.canvasView.hitTest(enlargedEdge) === presentation.canvasView.inputSurface)
        #expect(
            abs(presentation.canvasView.renderingScale - expectedMagnification)
                < 0.001
        )
        #expect(presentation.canvasView.renderingView.layer?.affineTransform().isIdentity == true)
        #expect(
            presentation.canvasView.frame.size == CGSize(
                width: 400 * expectedMagnification,
                height: 200 * expectedMagnification
            )
        )
    }

    @MainActor
    @Test func copyPreservesTheExactSVGSourceRepresentation() throws {
        let fixture = try StaticStyledSVGFixture()
        defer { fixture.cleanUp() }
        let document = try SVGPreparedSourceLoader.loadSynchronously(fixture.url)
        let presentation = SVGPresentationController(source: document, autoplay: false)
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
    func mountedWindow(for presentation: SVGPresentationController) -> NSWindow {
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
        NativeTestApplication.order(window)
        return window
    }

    @MainActor
    func sample(_ presentation: SVGPresentationController) async throws -> SVGTimeSample {
        let value = try await presentation.evaluateInSVGDocument(
            """
            document.getElementById('smil').cx.animVal.value
            """
        )
        return try SVGTimeSample(smilX: #require(value as? NSNumber).doubleValue)
    }

    @MainActor
    func waitUntil(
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

    @MainActor
    func assertInteractiveScriptAndNativeHitTarget(
        in presentation: SVGPresentationController,
        window: NSWindow
    ) async throws {
        let canvas = presentation.canvasView
        let center = CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY)
        let pointerTarget = canvas.hitTest(center)
        #expect(
            pointerTarget === canvas.renderingView
                || pointerTarget?.isDescendant(of: canvas.renderingView) == true
        )
        #expect(canvas.window === window)
        let value = try await presentation.evaluateInSVGDocument(
            """
            document.documentElement.dispatchEvent(new MouseEvent('click', { bubbles: true }));
            document.documentElement.getAttribute('data-pointer');
            """
        )
        #expect(value as? String == "received")
    }
}
