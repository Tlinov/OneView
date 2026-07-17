import SwiftUI

struct TextDocumentCanvas: View {
    @ObservedObject var document: EditableTextDocument

    var body: some View {
        ZStack(alignment: .topTrailing) {
            content
            documentControls
                .padding(.top, 12)
                .padding(.trailing, 16)
        }
        .background(Color(nsColor: .textBackgroundColor))
    }

    @ViewBuilder
    private var content: some View {
        switch document.presentation {
        case .document:
            if let source = document.previewSource {
                MarkdownDocumentPreview(
                    source: source,
                    baseURL: document.url.deletingLastPathComponent(),
                    openSource: { document.presentation = .source }
                )
            } else {
                editor
            }
        case .source:
            editor
        }
    }

    private var editor: some View {
        TextDocumentEditor(source: Binding(
            get: { document.source },
            set: { value in document.replaceSource(value) }
        ))
    }

    private var documentControls: some View {
        HStack(spacing: 8) {
            if document.previewSource != nil {
                Picker("Режим", selection: $document.presentation) {
                    Text("Документ").tag(EditableTextDocument.Presentation.document)
                    Text("Исходник").tag(EditableTextDocument.Presentation.source)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 176)
            }

            Button(action: document.save) {
                Image(systemName: saveSymbol)
                    .frame(width: 28, height: 28)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(!document.isModified)
            .accessibilityLabel("Сохранить документ")
            .help(saveHelp)
        }
        .padding(6)
        .glassEffect(.regular.interactive(), in: Capsule())
        .allowsWindowActivationEvents()
    }

    private var saveSymbol: String {
        switch document.saveState {
        case .saved: "checkmark"
        case .modified: "square.and.arrow.down"
        case .saving: "ellipsis"
        case .failed: "exclamationmark.triangle"
        }
    }

    private var saveHelp: String {
        if case let .failed(message) = document.saveState {
            return message
        }
        return document.isModified ? "Сохранить" : "Сохранено"
    }
}
