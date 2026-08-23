import AppKit
import Foundation
import WebKit

public enum NativeTextInputError: Error {
    case missingWindow
    case rejectedFirstResponder
    case missingInputClient
    case replacementWasNotAccepted
}

@MainActor
public func replaceAllText(
    in webView: WKWebView,
    with replacement: String,
    timeout: Duration = .seconds(2)
) async throws {
    guard let window = webView.window else {
        throw NativeTextInputError.missingWindow
    }
    window.makeKeyAndOrderFront(nil)
    guard window.makeFirstResponder(webView) else {
        throw NativeTextInputError.rejectedFirstResponder
    }
    _ = try await webView.callAsyncJavaScript(
        "window.OneViewDocumentBridge.selectAll(); return true;",
        arguments: [:],
        in: nil,
        contentWorld: .page
    )
    guard let inputClient = window.firstResponder as? NSTextInputClient else {
        throw NativeTextInputError.missingInputClient
    }
    inputClient.insertText(
        replacement,
        replacementRange: NSRange(location: NSNotFound, length: 0)
    )

    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while clock.now < deadline {
        let source = try await webView.callAsyncJavaScript(
            "return window.OneViewDocumentBridge.inspect().source;",
            arguments: [:],
            in: nil,
            contentWorld: .page
        ) as? String
        if source == replacement { return }
        try await Task.sleep(for: .milliseconds(5))
    }
    throw NativeTextInputError.replacementWasNotAccepted
}
