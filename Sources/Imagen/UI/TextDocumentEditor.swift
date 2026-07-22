import AppKit
import SwiftUI

struct TextDocumentEditor: NSViewRepresentable {
    @Binding var source: String
    let isEditable: Bool
    let command: ViewerControls.Event?
    let resizeWindow: ViewerWindowZoomHandler
    let navigateHorizontally: (NavigationDirection) -> Void

    init(
        source: Binding<String>,
        isEditable: Bool,
        command: ViewerControls.Event? = nil,
        resizeWindow: @escaping ViewerWindowZoomHandler = { _, _ in nil },
        navigateHorizontally: @escaping (NavigationDirection) -> Void = { _ in }
    ) {
        _source = source
        self.isEditable = isEditable
        self.command = command
        self.resizeWindow = resizeWindow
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
        textView.resizeWindow = resizeWindow
        scrollView.documentView = textView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? NSTextView else { return }
        context.coordinator.acceptsEdits = isEditable
        textView.isEditable = isEditable
        if let textView = textView as? DocumentTextView {
            textView.navigateHorizontally = navigateHorizontally
            textView.resizeWindow = resizeWindow
            textView.consume(command)
        }
        if !isEditable, textView.window?.firstResponder === textView {
            textView.window?.makeFirstResponder(nil)
        }
        // Эхо собственного ввода: textView уже источник правды —
        // O(n)-сравнение строки с самой собой не выполняется.
        if context.coordinator.expectsEcho {
            context.coordinator.expectsEcho = false
            return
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
        var expectsEcho = false

        init(source: Binding<String>, acceptsEdits: Bool) {
            self.source = source
            self.acceptsEdits = acceptsEdits
        }

        func textDidChange(_ notification: Notification) {
            guard acceptsEdits, let textView = notification.object as? NSTextView else { return }
            expectsEcho = true
            source.wrappedValue = textView.string
        }
    }
}

private final class DocumentTextView: NSTextView {
    private static let baseFontSize: CGFloat = 14

    var navigateHorizontally: (NavigationDirection) -> Void = { _ in }
    var resizeWindow: ViewerWindowZoomHandler = { _, _ in nil }
    private var mediaNavigationGesture = MediaNavigationGesture()
    private var didScheduleInitialUndoReset = false
    private var documentMagnification: CGFloat = 1
    private let zoomController = TextDocumentZoomController()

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

    override func magnify(with event: NSEvent) {
        guard let factor = zoomController.factor(for: event) else { return }
        let screenAnchor = event.window?.convertPoint(toScreen: event.locationInWindow)
        zoom(by: factor, screenAnchor: screenAnchor)
    }

    func consume(_ command: ViewerControls.Event?) {
        guard let factor = zoomController.factor(for: command) else { return }
        zoom(by: factor)
    }

    private func zoom(by factor: CGFloat, screenAnchor: CGPoint? = nil) {
        guard let target = zoomController.targetMagnification(
            factor: factor,
            currentMagnification: documentMagnification,
            screenAnchor: screenAnchor,
            resizeWindow: resizeWindow
        ) else { return }
        applyMagnification(target)
    }

    private func applyMagnification(_ magnification: CGFloat) {
        documentMagnification = magnification
        font = .monospacedSystemFont(
            ofSize: Self.baseFontSize * magnification,
            weight: .regular
        )
    }
}
