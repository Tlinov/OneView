import AppKit
import Foundation
@testable import OneView
import SwiftUI
import Testing
import WebKit

protocol MarkdownGestureTestSupport {}

struct MarkdownSwipeSessionTests: MarkdownGestureTestSupport {
    @MainActor
    @Test("A same-document SwiftUI update preserves one precise swipe session")
    func sourceUpdateDoesNotRestartTheSwipe() async throws {
        let input = try MarkdownGestureInput(source: "# Initial document")
        defer { input.removeFixture() }
        let window = makeWindow(input: input)
        defer { window.orderOut(nil) }
        let webView = try await waitForWebView(in: window)
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "initial precise-swipe document",
            timeout: .seconds(15)
        ) { $0.source == input.source }
        let webProcessBlocker = Task { @MainActor in
            _ = try? await webView.evaluateJavaScript(
                "(() => { const end = performance.now() + 120; while (performance.now() < end) {} })()"
            )
        }
        await Task.yield()

        try sendPreciseSwipe(.began, delta: 60, at: CGPoint(x: 20, y: 20), in: webView)
        input.publish("# Updated during the swipe")
        try await waitUntil("same-document SwiftUI representation update") {
            input.renderedRevision == input.revision
        }
        try await waitUntil("navigation from the pending swipe") {
            input.directions == [.next]
        }

        try sendPreciseSwipe(.changed, delta: 60, at: CGPoint(x: 20, y: 20), in: webView)
        try await settleArbitration(in: webView)
        #expect(input.directions == [.next])
        try sendPreciseSwipe(.ended, delta: 0, at: CGPoint(x: 20, y: 20), in: webView)
        try sendMomentum(.begin, delta: 40, at: CGPoint(x: 20, y: 20), in: webView)
        try sendMomentum(.continuous, delta: 30, at: CGPoint(x: 20, y: 20), in: webView)
        try sendMomentum(.end, delta: 0, at: CGPoint(x: 20, y: 20), in: webView)
        try await settleArbitration(in: webView)
        #expect(input.directions == [.next])
        await webProcessBlocker.value
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "updated precise-swipe document",
            timeout: .seconds(15)
        ) { $0.source == input.source }
        try sendPreciseSwipe(.began, delta: 60, at: CGPoint(x: 20, y: 20), in: webView)
        try await waitUntil("next independent precise swipe") {
            input.directions == [.next, .next]
        }
    }
}

struct MarkdownMagnifiedViewportGestureTests: MarkdownGestureTestSupport {
    @MainActor
    @Test("A magnified document pans within its range and navigates at its edge")
    func magnifiedViewportUsesItsFactualHorizontalRange() async throws {
        let source = "let value = \"\(String(repeating: "0123456789", count: 80))\""
        let input = try MarkdownGestureInput(source: source, profile: .source(.swift))
        defer { input.removeFixture() }
        let window = makeWindow(input: input)
        defer { window.orderOut(nil) }
        let webView = try await readyWebView(input: input, in: window)
        webView.setMagnification(1.5, centeredAt: .zero)
        #expect(abs(webView.magnification - 1.5) < 0.001)
        let metrics = try await codeMetrics(in: webView)
        #expect(metrics.maximum > 100)

        try await setCodeOffset(metrics.maximum - 100, in: webView)
        try sendPreciseSwipe(.began, delta: 60, at: metrics.clientPoint, in: webView)
        try await settleArbitration(in: webView)
        #expect(input.directions.isEmpty)
        try sendPreciseSwipe(.ended, delta: 0, at: metrics.clientPoint, in: webView)

        try await setCodeOffset(metrics.maximum, in: webView)
        try sendPreciseSwipe(.began, delta: 60, at: metrics.clientPoint, in: webView)
        try await waitUntil("file navigation at the magnified viewport edge") {
            input.directions == [.next]
        }
        let finalMetrics = try await codeMetrics(in: webView)
        #expect(finalMetrics.maximum > 100)
    }
}

struct MarkdownScaledScrollerGestureTests: MarkdownGestureTestSupport {
    @MainActor
    @Test("Scaled WebKit coordinates still hit a nested wide code scroller")
    func scaledNestedScrollerHitTestUsesCSSCoordinates() async throws {
        let source = "let value = \"\(String(repeating: "0123456789", count: 80))\""
        let input = try MarkdownGestureInput(source: source, profile: .source(.swift))
        defer { input.removeFixture() }
        let window = makeWindow(input: input)
        defer { window.orderOut(nil) }
        let webView = try await readyWebView(input: input, in: window)
        webView.setMagnification(0.75, centeredAt: .zero)
        let metrics = try await codeMetrics(in: webView)
        #expect(metrics.maximum > 100)

        try await setCodeOffset(metrics.maximum - 3, in: webView)
        try sendLineSwipe(delta: 8, at: metrics.clientPoint, in: webView)
        try await settleArbitration(in: webView)
        #expect(input.directions.isEmpty)

        try await setCodeOffset(metrics.maximum, in: webView)
        try sendLineSwipe(delta: 1, at: metrics.clientPoint, in: webView)
        try await waitUntil("navigation at the scaled code boundary") {
            input.directions == [.next]
        }
    }
}

private extension MarkdownGestureTestSupport {
    @MainActor
    func makeWindow(input: MarkdownGestureInput) -> NSWindow {
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 620, height: 460),
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.contentViewController = NSHostingController(
            rootView: MarkdownGestureHarness(input: input)
        )
        NativeTestApplication.order(window)
        window.setContentSize(NSSize(width: 620, height: 460))
        return window
    }

    @MainActor
    func readyWebView(
        input: MarkdownGestureInput,
        in window: NSWindow
    ) async throws -> TextDocumentWebView {
        let webView = try await waitForWebView(in: window)
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "navigation gesture document",
            timeout: .seconds(15)
        ) { $0.source == input.source }
        return webView
    }

    @MainActor
    func waitForWebView(in window: NSWindow) async throws -> TextDocumentWebView {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(3))
        while clock.now < deadline {
            window.contentView?.layoutSubtreeIfNeeded()
            if let view = window.contentView.flatMap(findWebView) { return view }
            try await Task.sleep(for: .milliseconds(20))
        }
        return try #require(window.contentView.flatMap(findWebView))
    }

    @MainActor
    func findWebView(in root: NSView) -> TextDocumentWebView? {
        if let view = root as? TextDocumentWebView { return view }
        return root.subviews.lazy.compactMap(findWebView).first
    }

    @MainActor
    func settleArbitration(in webView: WKWebView) async throws {
        _ = try await MermaidDiagramIntegrationHarness.evaluate(webView, "document.readyState")
        try await Task.sleep(for: .milliseconds(30))
    }

    @MainActor
    func waitUntil(
        _ description: String,
        timeout: Duration = .seconds(3),
        _ condition: @escaping @MainActor () -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while !condition(), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        if !condition() { Issue.record("Timed out waiting for \(description)") }
    }
}

private extension MarkdownGestureTestSupport {
    @MainActor
    func codeMetrics(in webView: WKWebView) async throws -> GestureCodeMetrics {
        let json = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            """
            (() => {
              const scroller = document.querySelector('.cm-scroller');
              const line = document.querySelector('.cm-line');
              line.scrollIntoView({ block: 'center' });
              const rect = line.getBoundingClientRect();
              return JSON.stringify({
                clientX: rect.left + 40,
                clientY: rect.top + rect.height / 2,
                maximum: scroller.scrollWidth - scroller.clientWidth
              });
            })()
            """
        )
        return try JSONDecoder().decode(GestureCodeMetrics.self, from: Data(json.utf8))
    }

    @MainActor
    func setCodeOffset(_ offset: CGFloat, in webView: WKWebView) async throws {
        _ = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            """
            (() => {
              const scroller = document.querySelector('.cm-scroller');
              scroller.scrollLeft = \(offset);
              return String(scroller.scrollLeft);
            })()
            """
        )
    }

    @MainActor
    func sendPreciseSwipe(
        _ phase: CGScrollPhase,
        delta: Int32,
        at clientPoint: CGPoint,
        in webView: WKWebView
    ) throws {
        let event = try scrollEvent(
            delta: delta,
            kind: .precise(phase),
            clientPoint: clientPoint,
            webView: webView
        )
        webView.scrollWheel(with: event)
    }

    @MainActor
    func sendLineSwipe(
        delta: Int32,
        at clientPoint: CGPoint,
        in webView: WKWebView
    ) throws {
        let event = try scrollEvent(
            delta: delta,
            kind: .line,
            clientPoint: clientPoint,
            webView: webView
        )
        webView.scrollWheel(with: event)
    }

    @MainActor
    func sendMomentum(
        _ momentum: CGMomentumScrollPhase,
        delta: Int32,
        at clientPoint: CGPoint,
        in webView: WKWebView
    ) throws {
        let event = try scrollEvent(
            delta: delta,
            kind: .momentum(momentum),
            clientPoint: clientPoint,
            webView: webView
        )
        webView.scrollWheel(with: event)
    }

    @MainActor
    func scrollEvent(
        delta: Int32,
        kind: GestureScrollKind,
        clientPoint: CGPoint,
        webView: WKWebView
    ) throws -> NSEvent {
        let scale = webView.magnification
        let viewPoint = CGPoint(
            x: clientPoint.x * scale,
            y: webView.isFlipped
                ? clientPoint.y * scale
                : webView.bounds.height - clientPoint.y * scale
        )
        let window = try #require(webView.window)
        let screenPoint = window.convertPoint(toScreen: webView.convert(viewPoint, to: nil))
        let event = try #require(CGEvent(
            scrollWheelEvent2Source: nil,
            units: kind.unit,
            wheelCount: 2,
            wheel1: 0,
            wheel2: delta,
            wheel3: 0
        ))
        switch kind {
        case .line:
            break
        case let .precise(phase):
            event.setIntegerValueField(
                .scrollWheelEventScrollPhase,
                value: Int64(phase.rawValue)
            )
        case let .momentum(momentum):
            event.setIntegerValueField(
                .scrollWheelEventMomentumPhase,
                value: Int64(momentum.rawValue)
            )
        }
        event.flags = []
        let mainDisplayBounds = CGDisplayBounds(CGMainDisplayID())
        event.location = CGPoint(x: screenPoint.x, y: mainDisplayBounds.maxY - screenPoint.y)
        return try #require(NSEvent(cgEvent: event))
    }
}

@MainActor
private final class MarkdownGestureInput: ObservableObject {
    @Published private(set) var source: String
    let profile: TextDocumentPresentationProfile
    let url: URL
    private(set) var directions: [NavigationDirection] = []
    private(set) var revision = 0
    private(set) var renderedRevision = 0

    init(
        source: String,
        profile: TextDocumentPresentationProfile = .markdown
    ) throws {
        self.source = source
        self.profile = profile
        let fileExtension = profile == .source(.swift) ? "swift" : "md"
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-gesture-\(UUID().uuidString).\(fileExtension)")
        try Data(source.utf8).write(to: url)
    }

    func publish(_ source: String) {
        revision += 1
        self.source = source
    }

    func record(_ direction: NavigationDirection) {
        directions.append(direction)
    }

    func recordRender(_ revision: Int) {
        renderedRevision = max(renderedRevision, revision)
    }

    func removeFixture() {
        try? FileManager.default.removeItem(at: url)
    }
}

private struct MarkdownGestureHarness: View {
    @ObservedObject var input: MarkdownGestureInput

    var body: some View {
        TextDocumentFixtureView(
            source: input.source,
            presentationProfile: input.profile,
            documentURL: input.url,
            readinessPolicy: TextPresentationReadinessPolicy(
                preparationTimeout: .seconds(15),
                firstExactFrameTimeout: .seconds(10),
                rollbackTimeout: .seconds(3)
            ),
            isEditable: true,
            navigateHorizontally: input.record,
            replaceSource: { _ in true }
        )
        .background(MarkdownRepresentationUpdateReceipt(
            revision: input.revision,
            record: input.recordRender
        ))
    }
}

private struct MarkdownRepresentationUpdateReceipt: NSViewRepresentable {
    let revision: Int
    let record: (Int) -> Void

    func makeNSView(context _: Context) -> NSView {
        record(revision)
        return NSView()
    }

    func updateNSView(_: NSView, context _: Context) {
        record(revision)
    }
}

private struct GestureCodeMetrics: Decodable {
    let clientX: CGFloat
    let clientY: CGFloat
    let maximum: CGFloat

    var clientPoint: CGPoint {
        CGPoint(x: clientX, y: clientY)
    }
}

private enum GestureScrollKind {
    case line
    case precise(CGScrollPhase)
    case momentum(CGMomentumScrollPhase)

    var unit: CGScrollEventUnit {
        switch self {
        case .line: .line
        case .precise, .momentum: .pixel
        }
    }
}
