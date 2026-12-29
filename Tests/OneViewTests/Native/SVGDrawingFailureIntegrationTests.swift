import AppKit
import Foundation
@testable import OneView
import Testing
@preconcurrency import WebKit

extension SVGPresentationIntegrationTests {
    @MainActor
    @Test func failedOpeningImageDecodeCanRenderTheNextRegionAtDisplayResolution() async throws {
        try await withFilteredDrawing { presentation, window in
            let canvas = presentation.canvasView
            let webView = canvas.renderingView
            let controller = webView.configuration.userContentController
            let scripts = controller.userScripts.map {
                WKUserScript(
                    source: $0.source, injectionTime: $0.injectionTime, forMainFrameOnly: $0.isForMainFrameOnly
                )
            }
            controller.removeAllUserScripts()
            controller.addUserScript(WKUserScript(source: """
            const decode = HTMLImageElement.prototype.decode;
            HTMLImageElement.prototype.decode = function () {
              HTMLImageElement.prototype.decode = decode;
              window.firstDecodeFailed = true;
              return Promise.reject(new Error('Opening image unavailable'));
            };
            """, injectionTime: .atDocumentStart, forMainFrameOnly: true))
            for script in scripts {
                controller.addUserScript(script)
            }

            try await presentation.prepare()
            let retired = try await webView.evaluateJavaScript(
                "window.firstDecodeFailed && !window.__oneviewDrawingImage && !window.__oneviewOpeningImage"
            )
            try #require(retired as? Bool == true)
            presentation.revealFullDetail()
            Self.zoomDrawing(canvas, to: 2)
            try await expectDisplayedStripes(in: canvas, window: window)
            #expect(canvas.staticDrawing.presentsZoom)
            #expect(webView.alphaValue == 0)
        }
    }

    @MainActor
    @Test func failedRegionDeliveryRestoresOnlyTheLatestProvenWebKitScale() async throws {
        try await withFilteredDrawing { presentation, window in
            let canvas = presentation.canvasView
            let webView = canvas.renderingView
            try await breakRegionDelivery(in: presentation)
            let confirm = try #require(canvas.confirmWindowFrame)
            var proofScales: [CGFloat] = []
            canvas.confirmWindowFrame = { [weak canvas] request in
                let canvas = try #require(canvas)
                #expect(canvas.renderingView.alphaValue == 0)
                #expect(canvas.staticDrawing.presentsZoom)
                try await confirm(request)
                proofScales.append(canvas.renderingScale)
                if proofScales.count == 1 { Self.zoomDrawing(canvas, to: 2) }
            }
            Self.zoomDrawing(canvas, to: 1.5)
            try await waitUntil("the authored drawing is exposed at the newest scale") {
                !canvas.staticDrawing.presentsZoom && webView.alphaValue == 1
            }
            #expect(proofScales == [1.5, 2])
            #expect(canvas.renderingScale == 2 && canvas.intendedMagnification == 2)
            #expect(webView.bounds.size == CGSize(width: 1280, height: 960))
            #expect(!canvas.subviews.contains { $0 is NSImageView })
            #expect(presentation.resourceHandler.drawingPixels == nil)

            try await expectAuthoredStripes(in: webView, window: window)

            Self.zoomDrawing(canvas, to: 1)
            #expect(webView.alphaValue == 1 && canvas.renderingScale == 1)
            #expect(!canvas.staticDrawing.presentsZoom)
        }
    }

    @MainActor
    @Test func failedRegionAndAuthoredFrameReportTheLostDrawingOnce() async throws {
        try await withFilteredDrawing { presentation, _ in
            let canvas = presentation.canvasView
            try await breakRegionDelivery(in: presentation)
            var failures = 0
            presentation.onSessionFailure { _ in failures += 1 }
            canvas.confirmWindowFrame = { _ in throw PresentationPreparationError.renderingFailed }
            Self.zoomDrawing(canvas, to: 2)
            try await waitUntil("the owner received the exact-frame failure") { failures == 1 }
            #expect(canvas.renderingView.alphaValue == 0)
            #expect(canvas.staticDrawing.presentsZoom)
            #expect(failures == 1)
        }
    }

    @MainActor
    @Test func stalledRegionRequestReleasesItsReplyAndShowsTheAuthoredDrawing() async throws {
        let policy = SVGReadinessPolicy(navigationTimeout: .seconds(2), documentReadyTimeout: .milliseconds(500))
        try await withFilteredDrawing(policy: policy) { presentation, window in
            try await presentation.prepare()
            presentation.revealFullDetail()
            let canvas = presentation.canvasView
            _ = try await canvas.renderingView.evaluateJavaScript("""
            window.fetch = () => new Promise(resolve => { window.completeLate = resolve; });
            void 0;
            """)
            let started = ContinuousClock.now
            Self.zoomDrawing(canvas, to: 2)
            try await waitUntil("the pending request owns the reply") {
                presentation.resourceHandler.drawingPixels != nil
            }
            try await waitUntil("the original document replaced the stalled preview") {
                !canvas.staticDrawing.presentsZoom
            }
            #expect(started.duration(to: .now) >= policy.documentReadyTimeout)
            _ = try await canvas.renderingView.evaluateJavaScript("window.completeLate()")
            #expect(presentation.resourceHandler.drawingPixels == nil)
            #expect(canvas.renderingScale == 2 && canvas.renderingView.alphaValue == 1)
            try await expectAuthoredStripes(in: canvas.renderingView, window: window)
        }
    }

    @MainActor
    @Test func processRecoveryRejectsThePreviousDrawingProofAtTheSameScale() async throws {
        try await withFilteredDrawing { presentation, _ in
            let canvas = presentation.canvasView
            try await breakRegionDelivery(in: presentation)
            let confirm = try #require(canvas.confirmWindowFrame)
            var pending: CheckedContinuation<Void, Never>?
            var observedCancellation: Bool?
            var proofCount = 0
            presentation.onSessionFailure { _ in Issue.record("An old proof failed the recovered document") }
            canvas.confirmWindowFrame = { request in
                proofCount += 1
                if proofCount == 1 {
                    await withCheckedContinuation { pending = $0 }
                    observedCancellation = Task.isCancelled
                    throw PresentationPreparationError.renderingFailed
                }
                try await confirm(request)
            }
            Self.zoomDrawing(canvas, to: 2)
            try await waitUntil("the original document requested a proof") { pending != nil }
            let previous = try #require(pending)
            presentation.webViewWebContentProcessDidTerminate(canvas.renderingView)
            try await waitUntil("the recovered document painted its own frame") {
                proofCount == 2 && !canvas.staticDrawing.presentsZoom
            }
            previous.resume()
            try await waitUntil("the expired proof was rejected") { observedCancellation != nil }
            #expect(observedCancellation == true)
            #expect(canvas.renderingScale == 2 && canvas.renderingView.alphaValue == 1)
        }
    }

    @MainActor
    @Test func invalidationCancelsTheOutstandingAuthoredDrawingProof() async throws {
        try await withFilteredDrawing { presentation, _ in
            let canvas = presentation.canvasView
            try await breakRegionDelivery(in: presentation)
            var pending: CheckedContinuation<Void, Never>?
            var observedCancellation: Bool?
            canvas.authoredDrawingFailed = { _ in Issue.record("A retired drawing reported a failure") }
            canvas.confirmWindowFrame = { _ in
                await withCheckedContinuation { pending = $0 }
                observedCancellation = Task.isCancelled
                throw PresentationPreparationError.renderingFailed
            }
            Self.zoomDrawing(canvas, to: 2)
            try await waitUntil("WebKit fallback requested a frame") { pending != nil }
            let proof = try #require(pending)
            presentation.invalidate()
            proof.resume()
            try await waitUntil("the retired frame proof returned") { observedCancellation != nil }
            #expect(observedCancellation == true)
            #expect(!canvas.staticDrawing.presentsZoom)
            #expect(presentation.resourceHandler.drawingPixels == nil)
        }
    }

    @MainActor
    private func expectAuthoredStripes(in webView: WKWebView, window: NSWindow) async throws {
        let configuration = WKSnapshotConfiguration()
        configuration.rect = CGRect(x: 16, y: 24, width: 128, height: 8)
        configuration.afterScreenUpdates = true
        let snapshot = try await WebKitFrameProbe().snapshot(
            of: webView, configuration: configuration, timeout: .seconds(2)
        )
        let image = try #require(snapshot.cgImage(forProposedRect: nil, context: nil, hints: nil))
        #expect(CGFloat(image.width) == 128 * window.backingScaleFactor)
        let stripe = try Self.pixelValues(in: image)
        let transitions = zip(stripe, stripe.dropFirst()).count { ($0.0 > 0.5) != ($0.1 > 0.5) }
        #expect((63 ... 65).contains(transitions))
        #expect((stripe.max() ?? 0) - (stripe.min() ?? 1) > 0.9)
    }

    @MainActor
    private func withFilteredDrawing(
        policy: SVGReadinessPolicy = .production,
        _ run: @MainActor (SVGPresentationController, NSWindow) async throws -> Void
    ) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = try stripedSVG(at: directory.appendingPathComponent("texture.svg"))
        let cache = SVGOpeningImageCache(directory: directory.appendingPathComponent("frames"))
        let presentation = SVGPresentationController(
            source: source, autoplay: false, readinessPolicy: policy, openingImageCache: cache
        )
        let window = mountedWindow(for: presentation)
        defer {
            presentation.invalidate()
            window.orderOut(nil)
        }
        try await run(presentation, window)
    }

    @MainActor
    private func breakRegionDelivery(in presentation: SVGPresentationController) async throws {
        try await presentation.prepare()
        presentation.revealFullDetail()
        let webView = presentation.canvasView.renderingView
        _ = try await webView.evaluateJavaScript("""
        window.fetch = () => Promise.reject(new Error('Region delivery failed'));
        void 0;
        """)
    }

    @MainActor
    private static func zoomDrawing(_ canvas: SVGCanvasView, to scale: CGFloat) {
        canvas.frame.size = CGSize(width: 640 * scale, height: 480 * scale)
        canvas.layoutSubtreeIfNeeded()
        canvas.imageCanvasSetMagnification(scale, centeredAt: .zero)
    }
}
