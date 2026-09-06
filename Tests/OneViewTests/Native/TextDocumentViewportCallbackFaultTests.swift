import AppKit
@testable import OneView
import Testing
@preconcurrency import WebKit

extension TextDocumentViewportRetirementTests {
    @MainActor
    @Test func heldPrepareEndsWithoutChangingTheWindowAndTheNextZoomWorks() async throws {
        let fixture = ViewportCallbackFixture(hold: .prepare(occurrence: 1))
        defer { fixture.close() }
        let initialFrame = fixture.window.frame

        fixture.controller.prepareDocumentLayout(in: fixture.webView)
        try await fixture.bridge.waitUntilHeld()
        try await fixture.waitForSettlement()

        #expect(fixture.window.frame == initialFrame)
        #expect(fixture.bridge.appliedRevision == 0)

        fixture.controller.zoom(
            by: 1.25,
            in: fixture.webView,
            windowScaler: fixture.windowScaler
        )
        try await fixture.waitForSettlement()
        let acceptedFrame = fixture.window.frame

        #expect(acceptedFrame.width > initialFrame.width)
        #expect(fixture.bridge.appliedRevision > 0)
        fixture.bridge.deliverLateReceipt()
        await Task.yield()
        #expect(fixture.window.frame == acceptedFrame)
    }

    @MainActor
    @Test func heldCommitRollsBackTheExactViewportAndTheNextZoomWorks() async throws {
        let fixture = ViewportCallbackFixture(hold: .commit(occurrence: 2))
        defer { fixture.close() }
        fixture.controller.prepareDocumentLayout(in: fixture.webView)
        try await fixture.waitForSettlement()
        let acceptedFrame = fixture.window.frame
        let acceptedViewport = fixture.bridge.snapshot

        fixture.controller.zoom(
            by: 1.25,
            in: fixture.webView,
            windowScaler: fixture.windowScaler
        )
        try await fixture.bridge.waitUntilHeld()
        #expect(fixture.window.frame.width > acceptedFrame.width)
        #expect(fixture.bridge.snapshot.editorViewportSize.width > acceptedViewport.editorViewportSize.width)

        try await fixture.waitForSettlement()

        #expect(fixture.window.frame == acceptedFrame)
        #expect(fixture.bridge.snapshot.matchesCamera(of: acceptedViewport))
        fixture.bridge.deliverLateReceipt()
        await Task.yield()
        #expect(fixture.window.frame == acceptedFrame)
        #expect(fixture.bridge.snapshot.matchesCamera(of: acceptedViewport))

        fixture.controller.zoom(
            by: 0.8,
            in: fixture.webView,
            windowScaler: fixture.windowScaler
        )
        try await fixture.waitForSettlement()

        #expect(fixture.window.frame.width < acceptedFrame.width)
        #expect(fixture.bridge.snapshot.editorViewportSize.width < acceptedViewport.editorViewportSize.width)
    }

    @MainActor
    @Test func failedRecoveryReportsOneTerminalViewportFailure() async throws {
        let fixture = ViewportCallbackFixture(
            hold: .commit(occurrence: 2),
            failure: .commit(occurrence: 3)
        )
        defer { fixture.close() }
        var failures: [Error] = []
        fixture.webView.onDocumentViewportFailure { failures.append($0) }
        fixture.controller.prepareDocumentLayout(in: fixture.webView)
        try await fixture.waitForSettlement()
        let acceptedFrame = fixture.window.frame

        fixture.controller.zoom(
            by: 1.25,
            in: fixture.webView,
            windowScaler: fixture.windowScaler
        )
        try await fixture.bridge.waitUntilHeld()
        try await fixture.waitForSettlement()

        #expect(fixture.window.frame == acceptedFrame)
        #expect(failures.count == 1)
        #expect(
            failures.first as? TextDocumentBridgeError
                == .failed(code: "viewport_recovery_failed")
        )
        fixture.bridge.deliverLateReceipt()
        await Task.yield()
        #expect(failures.count == 1)
    }
}

private extension TextDocumentViewportSnapshot {
    func matchesCamera(of other: TextDocumentViewportSnapshot) -> Bool {
        scrollOffset == other.scrollOffset
            && editorViewportSize == other.editorViewportSize
            && visualViewportSize == other.visualViewportSize
            && cameraRemainder == other.cameraRemainder
    }
}

@MainActor
private final class ViewportCallbackFixture {
    let webView: TextDocumentWebView
    let window: NSWindow
    let bridge: ViewportJavaScriptBridge
    let controller: TextDocumentViewportController
    private let baseContentSize = CGSize(width: 640, height: 480)

    init(
        hold: ViewportJavaScriptBridge.Hold,
        failure: ViewportJavaScriptBridge.Hold? = nil
    ) {
        webView = TextDocumentWebView(
            frame: CGRect(origin: .zero, size: baseContentSize),
            configuration: WKWebViewConfiguration()
        )
        window = NSWindow(
            contentRect: CGRect(x: 120, y: 120, width: baseContentSize.width, height: baseContentSize.height),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.contentView = webView
        webView.frame = window.contentView?.bounds ?? .zero
        webView.autoresizingMask = [.width, .height]
        NativeTestApplication.present(window)
        window.contentView?.layoutSubtreeIfNeeded()
        let viewportSize = CGSize(
            width: max(1, webView.bounds.width - webView.safeAreaInsets.left - webView.safeAreaInsets.right),
            height: max(1, webView.bounds.height - webView.safeAreaInsets.top - webView.safeAreaInsets.bottom)
        )
        bridge = ViewportJavaScriptBridge(
            initialViewportSize: viewportSize,
            hold: hold,
            failure: failure
        )
        controller = TextDocumentViewportController(
            bridge: .live(frameProbe: WebKitFrameProbe(asyncJavaScriptStarter: bridge.start)),
            timingPolicy: TextDocumentViewportTimingPolicy(
                forwardTimeout: .milliseconds(250),
                recoveryTimeout: .milliseconds(250)
            )
        )
    }

    var windowScaler: TextDocumentWindowScaler {
        TextDocumentWindowScaler(
            resolveMagnification: { $0 },
            plan: { [weak self] magnification in
                guard let self else { return nil }
                let contentSize = CGSize(
                    width: baseContentSize.width * magnification,
                    height: baseContentSize.height * magnification
                )
                let sourceFrame = window.frame
                let targetSize = window.frameRect(
                    forContentRect: CGRect(origin: .zero, size: contentSize)
                ).size
                return ViewerWindowZoomPlan(
                    sourceFrame: sourceFrame,
                    targetFrame: CGRect(
                        x: sourceFrame.midX - targetSize.width / 2,
                        y: sourceFrame.midY - targetSize.height / 2,
                        width: targetSize.width,
                        height: targetSize.height
                    ),
                    contentSize: contentSize,
                    sourceMagnification: 1,
                    magnification: magnification,
                    anchor: CGPoint(x: sourceFrame.midX, y: sourceFrame.midY),
                    backingScale: window.backingScaleFactor
                )
            },
            commit: { [weak self] plan in
                guard let self else { return nil }
                let tolerance = 0.5 / max(plan.backingScale, 1)
                guard frameMatches(window.frame, plan.sourceFrame, tolerance: tolerance) else {
                    return nil
                }
                window.setFrame(plan.targetFrame, display: false)
                window.contentView?.layoutSubtreeIfNeeded()
                return ViewerWindowZoomTransition(
                    contentSize: window.contentRect(forFrameRect: window.frame).size
                )
            }
        )
    }

    func waitForSettlement() async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(1))
        while !controller.isSettled, clock.now < deadline {
            await Task.yield()
        }
        try #require(controller.isSettled)
    }

    func close() {
        controller.invalidate()
        window.orderOut(nil)
    }

    private func frameMatches(_ lhs: CGRect, _ rhs: CGRect, tolerance: CGFloat) -> Bool {
        abs(lhs.minX - rhs.minX) <= tolerance
            && abs(lhs.minY - rhs.minY) <= tolerance
            && abs(lhs.width - rhs.width) <= tolerance
            && abs(lhs.height - rhs.height) <= tolerance
    }
}

@MainActor
private final class ViewportJavaScriptBridge {
    enum Hold: Equatable {
        case prepare(occurrence: Int)
        case commit(occurrence: Int)
    }

    private struct State: Equatable {
        var appliedRevision = 0
        var viewportSize: CGSize
        var scrollOffset = CGPoint(x: 17, y: 29)
        var cameraRemainder = CGPoint(x: 0.25, y: -0.25)
    }

    private let hold: Hold
    private let failure: Hold?
    private var state: State
    private var preparedPayload: [String: Any]?
    private var prepareCount = 0
    private var commitCount = 0
    private var heldReceipt: (
        completion: WebKitFrameProbe.JavaScriptCompletion,
        result: Result<Any?, Error>
    )?

    init(
        initialViewportSize: CGSize,
        hold: Hold,
        failure: Hold? = nil
    ) {
        state = State(viewportSize: initialViewportSize)
        self.hold = hold
        self.failure = failure
    }

    var appliedRevision: Int {
        state.appliedRevision
    }

    var snapshot: TextDocumentViewportSnapshot {
        TextDocumentViewportSnapshot(bridgeValue: bridgeValue(status: nil))!
    }

    func start(
        _: WKWebView,
        _: String,
        _ arguments: [String: Any],
        _ completion: @escaping WebKitFrameProbe.JavaScriptCompletion
    ) {
        if let payload = arguments["payload"] as? [String: Any] {
            prepareCount += 1
            let revision = (payload["revision"] as? NSNumber)?.intValue ?? 0
            if revision > state.appliedRevision {
                preparedPayload = payload
            }
            completeOrHold(
                point: .prepare(occurrence: prepareCount),
                completion: completion,
                value: bridgeValue(status: revision > state.appliedRevision ? "prepared" : "stale")
            )
            return
        }
        if let revision = (arguments["revision"] as? NSNumber)?.intValue {
            commitCount += 1
            if let payload = preparedPayload, (payload["revision"] as? NSNumber)?.intValue == revision {
                state.appliedRevision = revision
                state.viewportSize = CGSize(
                    width: (payload["viewportWidth"] as? NSNumber)?.doubleValue ?? state.viewportSize.width,
                    height: (payload["viewportHeight"] as? NSNumber)?.doubleValue ?? state.viewportSize.height
                )
                if payload["resetsCamera"] as? Bool == true {
                    state.scrollOffset = CGPoint(
                        x: (payload["restoredScrollLeft"] as? NSNumber)?.doubleValue ?? 0,
                        y: (payload["restoredScrollTop"] as? NSNumber)?.doubleValue ?? 0
                    )
                    state.cameraRemainder = CGPoint(
                        x: (payload["restoredCameraX"] as? NSNumber)?.doubleValue ?? 0,
                        y: (payload["restoredCameraY"] as? NSNumber)?.doubleValue ?? 0
                    )
                }
                preparedPayload = nil
            }
            completeOrHold(
                point: .commit(occurrence: commitCount),
                completion: completion,
                value: bridgeValue(status: "applied")
            )
            return
        }
        completion(.success(bridgeValue(status: nil)))
    }

    func waitUntilHeld() async throws {
        if heldReceipt != nil { return }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(1))
        while heldReceipt == nil, clock.now < deadline {
            await Task.yield()
        }
        guard heldReceipt != nil else {
            Issue.record("The selected viewport callback was not held")
            throw CancellationError()
        }
    }

    func deliverLateReceipt() {
        let receipt = heldReceipt
        heldReceipt = nil
        receipt?.completion(receipt?.result ?? .failure(CancellationError()))
    }

    private func completeOrHold(
        point: Hold,
        completion: @escaping WebKitFrameProbe.JavaScriptCompletion,
        value: [String: Any]
    ) {
        if point == failure {
            completion(.failure(TextDocumentBridgeError.failed(code: "forced_viewport_failure")))
            return
        }
        let result: Result<Any?, Error> = .success(value)
        guard point == hold else {
            completion(result)
            return
        }
        heldReceipt = (completion, result)
    }

    private func bridgeValue(status: String?) -> [String: Any] {
        var value: [String: Any] = [
            "appliedRevision": state.appliedRevision,
            "viewportWidth": Double(state.viewportSize.width),
            "viewportHeight": Double(state.viewportSize.height),
            "visualWidth": Double(state.viewportSize.width),
            "visualHeight": Double(state.viewportSize.height),
            "scrollLeft": Double(state.scrollOffset.x),
            "scrollTop": Double(state.scrollOffset.y),
            "scrollRemainderX": Double(state.cameraRemainder.x),
            "scrollRemainderY": Double(state.cameraRemainder.y),
        ]
        if let status { value["status"] = status }
        return value
    }
}
