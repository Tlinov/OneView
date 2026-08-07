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

    private weak var webView: WKWebView?
    /// Хост живёт как subview WKWebView; слабая ссылка рвёт цикл
    /// finder → host → rootView → finder при закрытии окна с открытым баром.
    private weak var barHost: NSHostingView<TextDocumentFindBar>?

    func toggle(in webView: WKWebView) {
        if isVisible {
            close()
        } else {
            open(in: webView)
        }
    }

    func open(in webView: WKWebView) {
        self.webView = webView
        if barHost == nil {
            let host = NSHostingView(rootView: TextDocumentFindBar(finder: self))
            host.translatesAutoresizingMaskIntoConstraints = false
            webView.addSubview(host)
            NSLayoutConstraint.activate([
                host.topAnchor.constraint(equalTo: webView.topAnchor, constant: 12),
                host.trailingAnchor.constraint(equalTo: webView.trailingAnchor, constant: -60),
            ])
            barHost = host
        }
        hasMatch = true
        isVisible = true
    }

    func close() {
        isVisible = false
        hasMatch = true
        barHost?.removeFromSuperview()
        barHost = nil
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
                "return window.ImagenDocumentBridge?.find(query, backwards) === true",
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
                TextField("Найти", text: $finder.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .frame(width: 160)
                    .focused($isFieldFocused)
                    .foregroundStyle(finder.hasMatch ? .primary : Color.red)
                    .onSubmit(finder.findNext)
                    .onChange(of: finder.query) { _, _ in finder.findNext() }
                    .onExitCommand(perform: finder.close)

                Button(action: finder.findPrevious) {
                    Image(systemName: "chevron.left")
                }
                .accessibilityLabel("Предыдущее совпадение")

                Button(action: finder.findNext) {
                    Image(systemName: "chevron.right")
                }
                .accessibilityLabel("Следующее совпадение")

                Button(action: finder.close) {
                    Image(systemName: "xmark")
                }
                .accessibilityLabel("Закрыть поиск")
            }
            .buttonStyle(FindBarButtonStyle())
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .glassEffect(.regular.interactive(), in: Capsule())
            .allowsWindowActivationEvents()
            .onAppear { isFieldFocused = true }
            .accessibilityLabel("Поиск в документе")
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
