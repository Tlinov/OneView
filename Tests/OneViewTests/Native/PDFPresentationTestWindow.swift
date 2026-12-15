import AppKit
@testable import OneView

/// PDFKit's page tile tree is a window-backed AppKit surface. The serialized
/// integration suite therefore exercises every live controller in the same
/// persistent window, matching the one-window production lifecycle instead of
/// repeatedly rendering unattached PDFViews into temporary hosts.
@MainActor
final class PDFPresentationTestWindow {
    static let shared = PDFPresentationTestWindow()

    let host: PresentationPreparationHostView
    private let window: NSWindow

    private init() {
        NativeTestApplication.prepareForVisibleEvidence()
        let frame = CGRect(x: 0, y: 0, width: 600, height: 400)
        host = PresentationPreparationHostView(frame: frame)
        window = NSWindow(
            contentRect: frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = host
        NativeTestApplication.present(window)
    }
}

@MainActor
func waitForPDFPreparation(
    timeout: Duration = .seconds(1),
    _ condition: @escaping @MainActor () async -> Bool
) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while await !condition() {
        guard clock.now < deadline else { throw PresentationPreparationError.timedOut }
        try await Task.sleep(for: .milliseconds(5))
    }
}
