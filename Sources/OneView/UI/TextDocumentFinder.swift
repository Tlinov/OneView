import AppKit
import SwiftUI
import WebKit

/// Поиск по полному EditorState: CodeMirror находит и прокручивает к строкам,
/// которых нет в виртуализированном DOM WKWebView.
@MainActor
final class TextDocumentFinder: ObservableObject {
    @Published var query = ""
    @Published private(set) var isVisible = false
    @Published private(set) var hasMatch = true
    @Published private(set) var focusRequest = 0

    private weak var webView: WKWebView?

    func attach(to webView: WKWebView) {
        self.webView = webView
    }

    func detach(from webView: WKWebView) {
        if self.webView === webView {
            self.webView = nil
        }
    }

    func open() {
        hasMatch = true
        isVisible = true
        focusRequest &+= 1
    }

    func close() {
        isVisible = false
        hasMatch = true
        webView?.window?.makeFirstResponder(webView)
    }

    func findNext() {
        find(forward: true)
    }

    func findPrevious() {
        find(forward: false)
    }

    private func find(forward: Bool) {
        guard let webView, !query.isEmpty else { return }
        let query = query
        Task { [weak self] in
            let result = try? await webView.callAsyncJavaScript(
                "return window.OneViewDocumentBridge?.find(query, backwards) === true",
                arguments: ["query": query, "backwards": !forward],
                in: nil,
                contentWorld: .page
            )
            guard let self, self.query == query else { return }
            hasMatch = result as? Bool ?? false
        }
    }
}

struct TextDocumentFindBar: View {
    @ObservedObject var finder: TextDocumentFinder
    @FocusState private var isFieldFocused: Bool

    var body: some View {
        if finder.isVisible {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                TextField(OneViewL10n.string("text.find"), text: $finder.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .frame(minWidth: 72, idealWidth: 160, maxWidth: 220)
                    .focused($isFieldFocused)
                    .foregroundStyle(finder.hasMatch ? .primary : Color.red)
                    .onSubmit(finder.findNext)
                    .onChange(of: finder.query) { _, _ in finder.findNext() }
                    .onExitCommand(perform: finder.close)

                Button(action: finder.findPrevious) {
                    Image(systemName: "chevron.left")
                }
                .accessibilityLabel(OneViewL10n.string("text.find.previous"))

                Button(action: finder.findNext) {
                    Image(systemName: "chevron.right")
                }
                .accessibilityLabel(OneViewL10n.string("text.find.next"))

                Button(action: finder.close) {
                    Image(systemName: "xmark")
                }
                .accessibilityLabel(OneViewL10n.string("text.find.close"))
            }
            .buttonStyle(FindBarButtonStyle())
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .glassEffect(.regular.interactive(), in: Capsule())
            .environment(\.colorScheme, .light)
            .allowsWindowActivationEvents()
            .onAppear { isFieldFocused = true }
            .onChange(of: finder.focusRequest) { _, _ in isFieldFocused = true }
            .accessibilityLabel(OneViewL10n.string("text.find.accessibility"))
        }
    }
}

private struct FindBarButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.primary)
            .opacity(isEnabled ? (configuration.isPressed ? 0.5 : 0.8) : 0.25)
            .frame(width: 20, height: 20)
            .contentShape(Rectangle())
    }
}
