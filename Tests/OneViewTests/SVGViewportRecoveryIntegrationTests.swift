import AppKit
@testable import OneView
import Testing
@preconcurrency import WebKit

@Suite(.serialized)
struct SVGViewportRecoveryIntegrationTests {
    @MainActor
    @Test func exactReloadCompletesARejectedRollbackAndRetiresItsCover() async throws {
        let receiptDriver = SVGRecoveryReceiptDriver(succeedsFromCall: 3)
        let harness = try await SVGRecoveryHarness.make(receiptDriver: receiptDriver)
        defer { harness.cleanUp() }
        var failures: [String] = []
        harness.presentation.onSessionFailure { failures.append($0.localizedDescription) }

        harness.triggerRefinement()
        try await waitUntil {
            receiptDriver.callCount >= 3
                && !harness.presentation.canvasView.hasMagnificationTransitionBuffer
        }

        #expect(failures.isEmpty)
        #expect(receiptDriver.callCount == 3)
        #expect(!harness.presentation.canvasView.hasMagnificationRecoveryCover)
        #expect(abs(harness.presentation.canvasView.renderingMagnification - 1) < 0.001)
    }

    @MainActor
    @Test func terminalRecoveryFailureNotifiesItsSessionOnceUntilInvalidation() async throws {
        let receiptDriver = SVGRecoveryReceiptDriver(succeedsFromCall: nil)
        let harness = try await SVGRecoveryHarness.make(receiptDriver: receiptDriver)
        defer { harness.cleanUp() }
        var failures: [String] = []
        harness.presentation.onSessionFailure { failures.append($0.localizedDescription) }

        harness.triggerRefinement()
        try await waitUntil { failures.count == 1 }

        #expect(receiptDriver.callCount == 3)
        #expect(!harness.presentation.canvasView.hasMagnificationRecoveryCover)
        try await Task.sleep(for: .milliseconds(80))
        #expect(failures.count == 1)
        await #expect(throws: PresentationPreparationError.timedOut) {
            try await harness.presentation.prepare()
        }
        #expect(receiptDriver.callCount == 3)

        harness.presentation.invalidate()
        #expect(!harness.presentation.canvasView.hasMagnificationTransitionBuffer)
    }

    @MainActor
    private func waitUntil(
        timeout: Duration = .seconds(3),
        _ condition: @escaping @MainActor () -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while !condition(), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        if !condition() {
            Issue.record("Timed out waiting for SVG viewport recovery")
        }
    }
}

@MainActor
private final class SVGRecoveryReceiptDriver {
    private let succeedsFromCall: Int?
    private(set) var callCount = 0

    init(succeedsFromCall: Int?) {
        self.succeedsFromCall = succeedsFromCall
    }

    func start(
        completion: @escaping WebKitFrameProbe.JavaScriptCompletion
    ) {
        callCount += 1
        guard let succeedsFromCall, callCount >= succeedsFromCall else { return }
        completion(.success([
            "width": 400,
            "height": 200,
            "scale": 1,
        ]))
    }
}

@MainActor
private final class SVGRecoveryHarness {
    let fixture: LiveSVGFixture
    let presentation: SVGPresentationController
    let scrollView: ImageCanvasScrollView
    let window: NSWindow

    private init(
        fixture: LiveSVGFixture,
        presentation: SVGPresentationController,
        scrollView: ImageCanvasScrollView,
        window: NSWindow
    ) {
        self.fixture = fixture
        self.presentation = presentation
        self.scrollView = scrollView
        self.window = window
    }

    static func make(
        receiptDriver: SVGRecoveryReceiptDriver
    ) async throws -> SVGRecoveryHarness {
        let fixture = try LiveSVGFixture()
        let frameProbe = WebKitFrameProbe(
            asyncJavaScriptStarter: { _, _, _, completion in
                receiptDriver.start(completion: completion)
            }
        )
        let presentation = try SVGPresentationController(
            source: SVGPreparedSourceLoader.loadSynchronously(fixture.url),
            autoplay: false,
            frameProbe: frameProbe,
            readinessPolicy: SVGReadinessPolicy(
                navigationTimeout: .seconds(2),
                firstFrameTimeout: .seconds(2),
                transitionSnapshotTimeout: .milliseconds(100),
                zoomExactFrameTimeout: .milliseconds(30)
            )
        )
        let viewport = CGSize(width: 400, height: 200)
        let window = NSWindow(
            contentRect: CGRect(origin: CGPoint(x: 80, y: 80), size: viewport),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        let scrollView = ImageCanvasScrollView(frame: CGRect(origin: .zero, size: viewport))
        scrollView.contentScalingMode = .documentResize
        scrollView.documentView = presentation.canvasView
        scrollView.updateImagePointSize(presentation.source.sourceGeometry.size)
        window.contentView = scrollView
        window.makeKeyAndOrderFront(nil)
        try await presentation.prepare()
        scrollView.layoutSubtreeIfNeeded()
        scrollView.fitImage()
        return SVGRecoveryHarness(
            fixture: fixture,
            presentation: presentation,
            scrollView: scrollView,
            window: window
        )
    }

    func triggerRefinement() {
        let anchor = CGPoint(x: 200, y: 100)
        scrollView.handleMagnificationGesture(
            phase: .began,
            magnification: 0.2,
            centeredAt: anchor
        )
        scrollView.handleMagnificationGesture(
            phase: .ended,
            magnification: 0,
            centeredAt: anchor
        )
    }

    func cleanUp() {
        presentation.invalidate()
        window.orderOut(nil)
        fixture.cleanUp()
    }
}
