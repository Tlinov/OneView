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
        let scrollView = DocumentTextScrollView(lastCommandID: command?.id)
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
    private enum ScrollAxis {
        case horizontal
        case vertical

        static func dominant(for event: NSEvent) -> ScrollAxis? {
            let horizontal = abs(event.scrollingDeltaX)
            let vertical = abs(event.scrollingDeltaY)
            guard horizontal > 0 || vertical > 0 else { return nil }
            return horizontal > vertical ? .horizontal : .vertical
        }

        func displacement(from origin: CGPoint, to destination: CGPoint) -> CGFloat {
            switch self {
            case .horizontal: abs(destination.x - origin.x)
            case .vertical: abs(destination.y - origin.y)
            }
        }
    }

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
        guard let scrollView = enclosingScrollView,
              let axis = ScrollAxis.dominant(for: event),
              hasUsableScrollRange(in: scrollView, along: axis)
        else {
            routeNavigation(event, otherwiseScroll: true)
            return
        }
        guard event.hasPreciseScrollingDeltas else {
            mediaNavigationGesture.reset()
            super.scrollWheel(with: event)
            return
        }

        let origin = scrollView.contentView.bounds.origin
        setViewportOrigin(
            ScrollViewportGeometry.proposedOrigin(
                for: event,
                from: origin,
                magnification: scrollView.magnification,
                documentIsFlipped: isFlipped
            ),
            in: scrollView
        )
        let scrolledOrigin = scrollView.contentView.bounds.origin
        let tolerance = 0.5 / max(window?.backingScaleFactor ?? 1, 1)
        if axis.displacement(from: origin, to: scrolledOrigin) > tolerance {
            mediaNavigationGesture.reset()
            return
        }
        if scrolledOrigin != origin {
            setViewportOrigin(origin, in: scrollView)
        }
        routeNavigation(event, otherwiseScroll: false)
    }

    private func setViewportOrigin(_ origin: CGPoint, in scrollView: NSScrollView) {
        var bounds = scrollView.contentView.bounds
        bounds.origin = origin
        scrollView.contentView.scroll(
            to: scrollView.contentView.constrainBoundsRect(bounds).origin
        )
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    private func routeNavigation(_ event: NSEvent, otherwiseScroll: Bool) {
        if case let .horizontal(direction) = mediaNavigationGesture.consume(event) {
            navigateHorizontally(direction)
        } else if otherwiseScroll {
            super.scrollWheel(with: event)
        }
    }

    private func hasUsableScrollRange(
        in scrollView: NSScrollView,
        along axis: ScrollAxis
    ) -> Bool {
        guard let documentView = scrollView.documentView else { return false }
        let document = documentView.frame.size
        let viewport = scrollView.documentVisibleRect.size
        let tolerance = 1 / max(window?.backingScaleFactor ?? 1, 1)
        switch axis {
        case .horizontal:
            return document.width - viewport.width > tolerance
        case .vertical:
            return document.height - viewport.height > tolerance
        }
    }
}

/// Owns the plain-text viewport. The text container keeps one logical width;
/// NSScrollView magnifies that stable layout instead of reflowing it via font changes.
private final class DocumentTextScrollView: NSScrollView {
    var scaleWindow: TextDocumentWindowScaleHandler = { _ in nil }
    private let zoomInput: TextZoomInputController
    private let viewportState = TextDocumentViewportState()

    init(lastCommandID: UUID?) {
        zoomInput = TextZoomInputController(lastCommandID: lastCommandID)
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) {
        zoomInput = TextZoomInputController()
        super.init(coder: coder)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        viewportState.rebaseAfterExternalResize(
            viewportWidth: contentSize.width,
            magnification: magnification
        )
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
        prepareDocumentLayout()
        viewportState.applyZoom(
            currentMagnification: magnification,
            factor: factor,
            scaleWindow: scaleWindow
        ) { [self] resolved in
            window?.contentView?.layoutSubtreeIfNeeded()
            setMagnification(resolved, centeredAt: anchor)
            applyDocumentLayout()
        }
    }

    private func prepareDocumentLayout() {
        guard documentView is NSTextView else { return }
        viewportState.prepare(
            viewportWidth: contentSize.width,
            magnification: magnification
        )
        applyDocumentLayout()
    }

    private func applyDocumentLayout() {
        guard let textView = documentView as? NSTextView,
              let logicalPageWidth = viewportState.logicalPageWidth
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
