import SwiftUI

/// One cancellable opening challenge, shared by the application and embedding.
/// The entered secret leaves this object on submission; it is never persisted.
@MainActor
package final class PDFPasswordPrompt: ObservableObject {
    @Published package private(set) var fileName: String?
    @Published package private(set) var isRetry = false
    private var requestID: UUID?
    private var continuation: CheckedContinuation<String, Error>?

    package init() {}

    package func request(for url: URL, retry: Bool) async throws -> String {
        cancel()
        let id = UUID()
        requestID = id
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                isRetry = retry
                fileName = url.lastPathComponent
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard self?.requestID == id else { return }
                self?.cancel()
            }
        }
    }

    package func submit(_ password: String) {
        finish(.success(password))
    }

    package func cancel() {
        finish(.failure(CancellationError()))
    }

    private func finish(_ result: Result<String, Error>) {
        let pending = continuation
        continuation = nil
        requestID = nil
        fileName = nil
        pending?.resume(with: result)
    }
}

package struct PDFPasswordPromptView: View {
    @ObservedObject private var prompt: PDFPasswordPrompt
    @State private var password = ""
    @FocusState private var focused: Bool

    package init(prompt: PDFPasswordPrompt) {
        self.prompt = prompt
    }

    package var body: some View {
        if let fileName = prompt.fileName {
            ZStack {
                Color.black.opacity(0.3).contentShape(Rectangle())
                VStack(alignment: .leading, spacing: 14) {
                    Label(OneViewL10n.string("pdf.password_title"), systemImage: "lock.doc")
                        .font(.headline)
                    Text(fileName).lineLimit(2).textSelection(.disabled)
                    SecureField(OneViewL10n.string("pdf.password"), text: $password)
                        .textFieldStyle(.roundedBorder)
                        .focused($focused)
                        .onSubmit(submit)
                    if prompt.isRetry {
                        Text(OneViewL10n.string("pdf.password_retry"))
                            .foregroundStyle(.red).font(.callout)
                    }
                    HStack {
                        Button(OneViewL10n.string("common.cancel")) { password = ""; prompt.cancel() }
                            .keyboardShortcut(.cancelAction)
                        Spacer()
                        Button(OneViewL10n.string("pdf.open"), action: submit)
                            .keyboardShortcut(.defaultAction)
                    }
                }
                .padding(22)
                .frame(idealWidth: 320, maxWidth: 360)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                .padding(20)
            }
            .onAppear { focused = true }
            .onDisappear { password = "" }
            .accessibilityIdentifier("viewer.pdf.password")
        }
    }

    private func submit() {
        let secret = password
        password = ""
        prompt.submit(secret)
    }
}

@MainActor
final class PDFPasswordHostingView: NSHostingView<PDFPasswordPromptView> {
    private let prompt: PDFPasswordPrompt
    init(prompt: PDFPasswordPrompt) {
        self.prompt = prompt
        super.init(rootView: PDFPasswordPromptView(prompt: prompt))
        sizingOptions = []
    }

    @available(*, unavailable)
    required init(rootView _: PDFPasswordPromptView) {
        fatalError("init(rootView:) is unavailable")
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        prompt.fileName == nil ? nil : super.hitTest(point)
    }
}
