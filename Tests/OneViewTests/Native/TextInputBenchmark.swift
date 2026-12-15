import AppKit
@testable import OneView
import WebKit

/// Time real key events through WebKit and the active Swift document. Inspecting
/// the entire editor state after each key would include an unrelated IPC copy.
@MainActor
final class TextInputBenchmark {
    private let presentation = TextPresentationController()
    private let window: NSWindow

    private var webView: TextDocumentWebView {
        presentation.surface.renderingView
    }

    init() {
        let frame = CGRect(x: 0, y: 0, width: 900, height: 640)
        window = NSWindow(contentRect: frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        presentation.canvasView.frame = frame
        window.contentView = presentation.canvasView
        NativeTestApplication.present(window)
    }

    func close() {
        presentation.invalidate()
        window.orderOut(nil)
    }

    var residentBytes: UInt64 {
        let process = (webView.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value ?? 0
        return DiagramBenchmarkProcessMemory.currentProcessResidentBytes +
            DiagramBenchmarkProcessMemory.residentBytes(processID: process)
    }

    func type(_ count: Int, into source: String) async throws -> [Double] {
        let document = EditableTextDocument(
            url: FileManager.default.temporaryDirectory.appendingPathComponent("input-\(source.utf8.count).txt"),
            format: .source(.plain),
            source: source
        )
        try await presentation.prepareReplacement(document)
        try await presentation.commitPreparedReplacement(document)
        presentation.update(behavior: .staging)
        NativeTestApplication.order(window, asKey: true)
        window.makeFirstResponder(webView)
        _ = try await webView.callAsyncJavaScript(
            "window.OneViewDocumentBridge.revealSource(position); return true;",
            arguments: ["position": source.utf16.count], in: nil, contentWorld: .page
        )

        var samples: [Double] = []
        let clock = ContinuousClock()
        for revision in 1 ... count {
            let event = try requireEvent("x")
            let deadline = clock.now.advanced(by: .seconds(2))
            let started = DispatchTime.now().uptimeNanoseconds
            webView.keyDown(with: event)
            while document.sourceRevision < revision, clock.now < deadline {
                try await Task.sleep(for: .milliseconds(1))
            }
            samples.append(Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000)
            guard document.sourceRevision == revision else { throw DiagramBenchmarkError.inputDidNotCommit }
        }
        let expected = source + String(repeating: "x", count: count)
        let value = try await webView.evaluateJavaScript("window.OneViewDocumentBridge.inspect().source")
        guard let rendered = value as? String, rendered.utf8.elementsEqual(expected.utf8),
              document.source.utf8.elementsEqual(expected.utf8)
        else {
            throw DiagramBenchmarkError.inputDidNotCommit
        }
        return samples
    }

    private func requireEvent(_ text: String) throws -> NSEvent {
        guard let event = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            characters: text,
            charactersIgnoringModifiers: text,
            isARepeat: false,
            keyCode: 0
        ) else { throw DiagramBenchmarkError.keyEventCreationFailed }
        return event
    }
}
