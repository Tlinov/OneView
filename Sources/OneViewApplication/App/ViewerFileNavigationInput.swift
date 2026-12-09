import AppKit
import OneView

/// Input ownership is a focus decision, never a file-format exception.
@MainActor
enum ViewerInputFocus {
    static func editor(containing responder: NSResponder?) -> TextDocumentWebView? {
        guard let view = responder as? NSView else { return nil }
        return sequence(first: view, next: \.superview).compactMap { $0 as? TextDocumentWebView }.first
    }

    static func ownsKeys(_ responder: NSResponder?) -> Bool {
        if let editor = editor(containing: responder) { return editor.isEditingDocument }
        if let text = responder as? NSTextView { return text.isEditable }
        // Lists and outlines (PDF table of contents) navigate their own rows.
        return responder is NSTextField || responder is NSSlider || responder is NSStepper
            || responder is NSTableView
    }
}

/// Menu validation cannot consume an unavailable key equivalent. This window
/// boundary also prevents PDFKit/AVKit from interpreting edge-file arrows as
/// their own page/seek commands when the corresponding file menu is disabled.
@MainActor
final class ViewerFileNavigationInput {
    private weak var window: NSWindow?
    private let viewer: ViewerModel
    private var monitor: Any?

    init(window: NSWindow, viewer: ViewerModel) {
        self.window = window
        self.viewer = viewer
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.consume(event) ? nil : event
        }
    }

    isolated deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }

    func consume(_ event: NSEvent) -> Bool {
        guard event.window === window,
              !ViewerInputFocus.ownsKeys(window?.firstResponder),
              event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift])
        else { return false }
        // A PDF reads continuously: its own arrow path scrolls first and
        // reaches sibling files only from a real horizontal edge.
        if case let .pdf(pdf) = viewer.committedPresentation {
            let viewer = viewer
            return pdf.handleArrowKey(event.keyCode, isRepeat: event.isARepeat) { direction in
                switch direction {
                case .previous: viewer.showPrevious()
                case .next: viewer.showNext()
                }
            }
        }
        switch event.keyCode {
        case 123: viewer.showPrevious()
        case 124: viewer.showNext()
        case 126 where viewer.navigableFrameCount > 1: viewer.showPreviousFrame()
        case 125 where viewer.navigableFrameCount > 1: viewer.showNextFrame()
        default: return false
        }
        return true
    }
}
