import SwiftUI

struct TextDocumentCanvas: View {
    @ObservedObject var document: EditableTextDocument
    let allowsEditing: Bool
    let viewportMemory: TextDocumentViewportMemory
    let command: ViewerControls.Event?
    let windowScaler: TextDocumentWindowScaler
    let navigateHorizontally: (NavigationDirection) -> Void

    init(
        document: EditableTextDocument,
        allowsEditing: Bool = true,
        viewportMemory: TextDocumentViewportMemory = TextDocumentViewportMemory(),
        command: ViewerControls.Event? = nil,
        windowScaler: TextDocumentWindowScaler = .inert,
        navigateHorizontally: @escaping (NavigationDirection) -> Void = { _ in }
    ) {
        self.document = document
        self.allowsEditing = allowsEditing
        self.viewportMemory = viewportMemory
        self.command = command
        self.windowScaler = windowScaler
        self.navigateHorizontally = navigateHorizontally
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            content
            if allowsEditing, Self.showsSaveControl(for: document.saveState) {
                documentControls
                    .padding(.top, 12)
                    .padding(.trailing, 16)
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
    }

    private var content: some View {
        TextDocumentPreview(
            source: document.source,
            sourceRevision: document.sourceRevision,
            presentationProfile: document.format.presentationProfile,
            documentURL: document.url,
            viewportMemory: viewportMemory,
            isEditable: allowsEditing && document.acceptsEdits,
            command: command,
            windowScaler: windowScaler,
            navigateHorizontally: navigateHorizontally,
            replaceSource: document.replaceSource
        )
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

    static func showsSaveControl(for state: EditableTextDocument.SaveState) -> Bool {
        state != .saved
    }
}
