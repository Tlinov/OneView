import AppKit
import SwiftUI

struct TextDocumentEditor: NSViewRepresentable {
    @Binding var source: String
    let isEditable: Bool
    let command: ViewerControls.Event?
    let scaleWindow: TextDocumentWindowScaleHandler
    let navigateHorizontally: (NavigationDirection) -> Void

    init(
        source: Binding<String>,
        isEditable: Bool,
        command: ViewerControls.Event? = nil,
        scaleWindow: @escaping TextDocumentWindowScaleHandler = { _ in nil },
        navigateHorizontally: @escaping (NavigationDirection) -> Void = { _ in }
    ) {
        _source = source
        self.isEditable = isEditable
        self.command = command
        self.scaleWindow = scaleWindow
        self.navigateHorizontally = navigateHorizontally
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(source: $source, acceptsEdits: isEditable)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = DocumentTextScrollView()
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.allowsMagnification = true
        scrollView.minMagnification = 0.1
        scrollView.maxMagnification = 16
        scrollView.scaleWindow = scaleWindow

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
        textView.autoresizingMask = []
        textView.textContainer?.widthTracksTextView = false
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
        if let scrollView = scrollView as? DocumentTextScrollView {
            scrollView.scaleWindow = scaleWindow
            scrollView.consume(command)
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

/// Owns the plain-text viewport. The text container keeps one logical width;
/// NSScrollView magnifies that stable layout instead of reflowing it via font changes.
private final class DocumentTextScrollView: NSScrollView {
    var scaleWindow: TextDocumentWindowScaleHandler = { _ in nil }
    private let zoomInput = TextZoomInputController()
    private var logicalPageWidth: CGFloat?
    private var isApplyingZoom = false

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        guard !isApplyingZoom, abs(magnification - 1) < 0.001, contentSize.width >= 100 else { return }
        logicalPageWidth = contentSize.width
        applyDocumentLayout()
    }

    override func layout() {
        super.layout()
        prepareDocumentLayout()
    }

    override func magnify(with event: NSEvent) {
        let fallback = CGPoint(x: documentVisibleRect.midX, y: documentVisibleRect.midY)
        let anchor = documentView?.convert(event.locationInWindow, from: nil) ?? fallback
        guard let step = zoomInput.step(
            phase: event.phase,
            magnification: event.magnification,
            viewportAnchor: anchor
        ) else { return }
        zoom(by: step.factor, centeredAt: step.viewportAnchor)
    }

    func consume(_ command: ViewerControls.Event?) {
        guard let factor = zoomInput.factor(for: command) else { return }
        zoom(
            by: factor,
            centeredAt: CGPoint(x: documentVisibleRect.midX, y: documentVisibleRect.midY)
        )
    }

    private func zoom(by factor: CGFloat, centeredAt anchor: CGPoint) {
        guard factor.isFinite, factor > 0, factor != 1 else { return }
        prepareDocumentLayout()
        let requested = min(magnification * factor, maxMagnification)
        isApplyingZoom = true
        let resolved = scaleWindow(requested)?.documentMagnification ?? max(1, requested)
        defer { isApplyingZoom = false }
        guard abs(resolved - magnification) > 0.000_001 else { return }
        window?.contentView?.layoutSubtreeIfNeeded()
        setMagnification(resolved, centeredAt: anchor)
        applyDocumentLayout()
    }

    private func prepareDocumentLayout() {
        guard documentView is NSTextView else { return }
        if logicalPageWidth == nil, contentSize.width > 0 {
            logicalPageWidth = contentSize.width
        }
        applyDocumentLayout()
    }

    private func applyDocumentLayout() {
        guard let textView = documentView as? NSTextView,
              let logicalPageWidth
        else { return }
        textView.minSize.width = logicalPageWidth
        textView.maxSize.width = logicalPageWidth
        if abs(textView.frame.width - logicalPageWidth) > 0.001 {
            textView.frame.size.width = logicalPageWidth
        }
        textView.textContainer?.containerSize.width = max(
            1,
            logicalPageWidth - textView.textContainerInset.width * 2
        )
    }
}
