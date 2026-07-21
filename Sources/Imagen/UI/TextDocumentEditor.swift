import AppKit
import SwiftUI

struct TextDocumentEditor: NSViewRepresentable {
    @Binding var source: String
    let isEditable: Bool
    let navigateHorizontally: (NavigationDirection) -> Void

    init(
        source: Binding<String>,
        isEditable: Bool,
        navigateHorizontally: @escaping (NavigationDirection) -> Void = { _ in }
    ) {
        _source = source
        self.isEditable = isEditable
        self.navigateHorizontally = navigateHorizontally
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(source: $source, acceptsEdits: isEditable)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true

        let textView = DocumentTextView()
        textView.delegate = context.coordinator
        textView.isEditable = isEditable
        textView.isRichText = false
        textView.allowsUndo = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.backgroundColor = .clear
        textView.textColor = .labelColor
        textView.insertionPointColor = .controlAccentColor
        textView.font = .monospacedSystemFont(ofSize: 14, weight: .regular)
        textView.textContainerInset = NSSize(width: 34, height: 108)
        textView.string = source
        textView.minSize = .zero
        textView.maxSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        )
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.lineFragmentPadding = 0
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.navigateHorizontally = navigateHorizontally
        scrollView.documentView = textView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? NSTextView else { return }
        context.coordinator.acceptsEdits = isEditable
        textView.isEditable = isEditable
        if let textView = textView as? DocumentTextView {
            textView.navigateHorizontally = navigateHorizontally
        }
        if !isEditable, textView.window?.firstResponder === textView {
            textView.window?.makeFirstResponder(nil)
        }
        guard textView.string != source else { return }
        let selection = textView.selectedRanges
        textView.string = source
        textView.selectedRanges = selection.filter {
            NSMaxRange($0.rangeValue) <= (source as NSString).length
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        private var source: Binding<String>
        var acceptsEdits: Bool

        init(source: Binding<String>, acceptsEdits: Bool) {
            self.source = source
            self.acceptsEdits = acceptsEdits
        }

        func textDidChange(_ notification: Notification) {
            guard acceptsEdits, let textView = notification.object as? NSTextView else { return }
            source.wrappedValue = textView.string
        }
    }
}

private final class DocumentTextView: NSTextView {
    var navigateHorizontally: (NavigationDirection) -> Void = { _ in }
    private var mediaNavigationGesture = MediaNavigationGesture()
    private var didScheduleInitialUndoReset = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window, !didScheduleInitialUndoReset else { return }
        didScheduleInitialUndoReset = true
        window.makeFirstResponder(self)
        DispatchQueue.main.async { [weak self] in
            self?.undoManager?.removeAllActions()
        }
    }

    override func scrollWheel(with event: NSEvent) {
        if case let .horizontal(direction) = mediaNavigationGesture.consume(event) {
            navigateHorizontally(direction)
        } else {
            super.scrollWheel(with: event)
        }
    }
}
