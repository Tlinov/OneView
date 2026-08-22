import SwiftUI

struct TextDocumentCanvas: View {
    @ObservedObject var document: EditableTextDocument
    @ObservedObject private var finder: TextDocumentFinder
    private let presentationSurface: TextDocumentPresentationSurface
    let allowsEditing: Bool
    let viewportMemory: TextDocumentViewportMemory
    let command: ViewerControls.Event?
    let windowScaler: TextDocumentWindowScaler
    let horizontalNavigationEnabled: Bool
    let canNavigateHorizontally: (NavigationDirection) -> Bool
    let navigateHorizontally: (NavigationDirection) -> Void

    init(
        document: EditableTextDocument,
        allowsEditing: Bool = true,
        viewportMemory: TextDocumentViewportMemory = TextDocumentViewportMemory(),
        command: ViewerControls.Event? = nil,
        windowScaler: TextDocumentWindowScaler = .inert,
        horizontalNavigationEnabled: Bool = true,
        canNavigateHorizontally: @escaping (NavigationDirection) -> Bool = { _ in true },
        navigateHorizontally: @escaping (NavigationDirection) -> Void = { _ in }
    ) {
        self.document = document
        presentationSurface = document.presentationSurface
        _finder = ObservedObject(wrappedValue: document.presentationSurface.finder)
        self.allowsEditing = allowsEditing
        self.viewportMemory = viewportMemory
        self.command = command
        self.windowScaler = windowScaler
        self.horizontalNavigationEnabled = horizontalNavigationEnabled
        self.canNavigateHorizontally = canNavigateHorizontally
        self.navigateHorizontally = navigateHorizontally
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            content
            if finder.isVisible || showsSaveControl {
                topBar
                    .padding(.top, 12)
                    .padding(.horizontal, 16)
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
    }

    private var content: some View {
        TextDocumentPreview(
            surface: presentationSurface,
            source: document.source,
            sourceRevision: document.sourceRevision,
            presentationSessionID: document.presentationSessionID,
            presentationProfile: document.format.presentationProfile,
            documentURL: document.url,
            viewportMemory: viewportMemory,
            isEditable: allowsEditing && document.acceptsEdits,
            command: command,
            windowScaler: windowScaler,
            horizontalNavigationEnabled: horizontalNavigationEnabled,
            canNavigateHorizontally: canNavigateHorizontally,
            navigateHorizontally: navigateHorizontally,
            replaceSource: document.replaceSource
        )
    }

    private var topBar: some View {
        HStack(alignment: .center, spacing: 8) {
            Spacer(minLength: 0)
            TextDocumentFindBar(finder: finder)
                .layoutPriority(1)
            if showsSaveControl {
                documentControls
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private var showsSaveControl: Bool {
        allowsEditing && Self.showsSaveControl(for: document.saveState)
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
