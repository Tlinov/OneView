import AppKit
import SwiftUI

struct TextDocumentEditor: NSViewRepresentable {
    @Binding var source: String

    func makeCoordinator() -> Coordinator {
        Coordinator(source: $source)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true

        let textView = NSTextView()
        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.allowsUndo = true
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
        scrollView.documentView = textView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context _: Context) {
        guard let textView = scrollView.documentView as? NSTextView,
              textView.string != source
        else { return }
        let selection = textView.selectedRanges
        textView.string = source
        textView.selectedRanges = selection.filter {
            NSMaxRange($0.rangeValue) <= (source as NSString).length
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        private var source: Binding<String>

        init(source: Binding<String>) {
            self.source = source
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            source.wrappedValue = textView.string
        }
    }
}
