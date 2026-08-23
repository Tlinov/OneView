import SwiftUI

package struct TextDocumentCanvas: View {
    @ObservedObject var presentation: TextPresentationController
    let allowsEditing: Bool
    let command: ViewerControls.Event?
    let windowScaler: TextDocumentWindowScaler
    let horizontalNavigationEnabled: Bool
    let canNavigateHorizontally: (NavigationDirection) -> Bool
    let navigateHorizontally: (NavigationDirection) -> Void
    let presentationDidMount: () -> Void

    package init(
        presentation: TextPresentationController,
        allowsEditing: Bool = true,
        command: ViewerControls.Event? = nil,
        windowScaler: TextDocumentWindowScaler = .inert,
        horizontalNavigationEnabled: Bool = true,
        canNavigateHorizontally: @escaping (NavigationDirection) -> Bool = { _ in true },
        navigateHorizontally: @escaping (NavigationDirection) -> Void = { _ in },
        presentationDidMount: @escaping () -> Void = {}
    ) {
        self.presentation = presentation
        self.allowsEditing = allowsEditing
        self.command = command
        self.windowScaler = windowScaler
        self.horizontalNavigationEnabled = horizontalNavigationEnabled
        self.canNavigateHorizontally = canNavigateHorizontally
        self.navigateHorizontally = navigateHorizontally
        self.presentationDidMount = presentationDidMount
    }

    package var body: some View {
        Group {
            if let document = presentation.document {
                ActiveTextDocumentCanvas(
                    presentation: presentation,
                    document: document,
                    allowsEditing: allowsEditing,
                    command: command,
                    windowScaler: windowScaler,
                    horizontalNavigationEnabled: horizontalNavigationEnabled,
                    canNavigateHorizontally: canNavigateHorizontally,
                    navigateHorizontally: navigateHorizontally,
                    presentationDidMount: presentationDidMount
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
    }

    package static func showsSaveControl(for state: EditableTextDocument.SaveState) -> Bool {
        state != .saved
    }
}

private struct ActiveTextDocumentCanvas: View {
    @ObservedObject var presentation: TextPresentationController
    @ObservedObject var document: EditableTextDocument
    @ObservedObject private var finder: TextDocumentFinder
    let allowsEditing: Bool
    let command: ViewerControls.Event?
    let windowScaler: TextDocumentWindowScaler
    let horizontalNavigationEnabled: Bool
    let canNavigateHorizontally: (NavigationDirection) -> Bool
    let navigateHorizontally: (NavigationDirection) -> Void
    let presentationDidMount: () -> Void

    init(
        presentation: TextPresentationController,
        document: EditableTextDocument,
        allowsEditing: Bool,
        command: ViewerControls.Event?,
        windowScaler: TextDocumentWindowScaler,
        horizontalNavigationEnabled: Bool,
        canNavigateHorizontally: @escaping (NavigationDirection) -> Bool,
        navigateHorizontally: @escaping (NavigationDirection) -> Void,
        presentationDidMount: @escaping () -> Void
    ) {
        self.presentation = presentation
        self.document = document
        _finder = ObservedObject(wrappedValue: presentation.finder)
        self.allowsEditing = allowsEditing
        self.command = command
        self.windowScaler = windowScaler
        self.horizontalNavigationEnabled = horizontalNavigationEnabled
        self.canNavigateHorizontally = canNavigateHorizontally
        self.navigateHorizontally = navigateHorizontally
        self.presentationDidMount = presentationDidMount
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            TextPresentationView(
                presentation: presentation,
                allowsEditing: allowsEditing,
                behavior: TextDocumentSurfaceBehavior(
                    command: command,
                    windowScaler: windowScaler,
                    horizontalNavigationEnabled: horizontalNavigationEnabled,
                    canNavigateHorizontally: canNavigateHorizontally,
                    navigateHorizontally: navigateHorizontally
                ),
                presentationDidMount: presentationDidMount
            )
            if finder.isVisible || showsSaveControl {
                topBar
                    .padding(.top, 12)
                    .padding(.horizontal, 16)
            }
        }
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
        allowsEditing && TextDocumentCanvas.showsSaveControl(for: document.saveState)
    }

    private var documentControls: some View {
        Button(action: document.save) {
            Image(systemName: saveSymbol)
                .frame(width: 28, height: 28)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!document.isModified)
        .accessibilityLabel(OneViewL10n.string("text.save_document"))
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
        return OneViewL10n.string(document.isModified ? "text.save" : "text.saved")
    }
}
