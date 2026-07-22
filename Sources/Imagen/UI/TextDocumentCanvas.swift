import SwiftUI

struct TextDocumentCanvas: View {
    @ObservedObject var document: EditableTextDocument
    let command: ViewerControls.Event?
    let resizeWindow: (CGFloat) -> ViewerWindowZoomTransition?
    let navigateHorizontally: (NavigationDirection) -> Void

    init(
        document: EditableTextDocument,
        command: ViewerControls.Event? = nil,
        resizeWindow: @escaping (CGFloat) -> ViewerWindowZoomTransition? = { _ in nil },
        navigateHorizontally: @escaping (NavigationDirection) -> Void = { _ in }
    ) {
        self.document = document
        self.command = command
        self.resizeWindow = resizeWindow
        self.navigateHorizontally = navigateHorizontally
    }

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
        if let presentation = document.markdownPresentation {
            MarkdownDocumentPreview(
                source: presentation.source,
                sourceRevision: document.sourceRevision,
                editingProfile: presentation.editingProfile,
                documentURL: document.url,
                isEditable: document.acceptsEdits,
                command: command,
                resizeWindow: resizeWindow,
                navigateHorizontally: navigateHorizontally,
                replaceSource: document.replaceDocumentSource
            )
        } else {
            editor
        }
    }

    private var editor: some View {
        TextDocumentEditor(source: Binding(
            get: { document.source },
            set: { value in document.replaceSource(value) }
        ), isEditable: document.acceptsEdits,
        command: command,
        resizeWindow: resizeWindow,
        navigateHorizontally: navigateHorizontally)
            .id(document.url.standardizedFileURL)
    }

    private var documentControls: some View {
        Button(action: document.save) {
            Image(systemName: saveSymbol)
                .frame(width: 28, height: 28)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!document.isModified)
        .accessibilityLabel("Сохранить документ")
        .help(saveHelp)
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
