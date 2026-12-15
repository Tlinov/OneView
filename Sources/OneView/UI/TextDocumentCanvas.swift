import SwiftUI

package struct TextDocumentCanvas: View {
    @ObservedObject var presentation: TextPresentationController
    let allowsEditing: Bool
    let showsControls: Bool
    let chromeClearance: CGFloat
    let command: ViewerControls.Event?
    let windowScaler: TextDocumentWindowScaler
    let horizontalNavigationEnabled: Bool
    let canNavigateHorizontally: (NavigationDirection) -> Bool
    let navigateHorizontally: (NavigationDirection) -> Void
    let presentationDidMount: () -> Void

    /// `chromeClearance` is the height of host chrome above the document;
    /// in-canvas controls sit below it only while that chrome is visible.
    package init(
        presentation: TextPresentationController,
        allowsEditing: Bool = true,
        showsControls: Bool = true,
        chromeClearance: CGFloat = 0,
        command: ViewerControls.Event? = nil,
        windowScaler: TextDocumentWindowScaler = .inert,
        horizontalNavigationEnabled: Bool = true,
        canNavigateHorizontally: @escaping (NavigationDirection) -> Bool = { _ in true },
        navigateHorizontally: @escaping (NavigationDirection) -> Void = { _ in },
        presentationDidMount: @escaping () -> Void = {}
    ) {
        self.presentation = presentation
        self.allowsEditing = allowsEditing
        self.showsControls = showsControls
        self.chromeClearance = chromeClearance
        self.command = command
        self.windowScaler = windowScaler
        self.horizontalNavigationEnabled = horizontalNavigationEnabled
        self.canNavigateHorizontally = canNavigateHorizontally
        self.navigateHorizontally = navigateHorizontally
        self.presentationDidMount = presentationDidMount
    }

    package var body: some View {
        ZStack {
            if let document = presentation.document {
                ActiveTextDocumentCanvas(
                    presentation: presentation,
                    document: document,
                    allowsEditing: allowsEditing,
                    showsControls: showsControls,
                    chromeClearance: chromeClearance,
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
        .environment(\.colorScheme, .dark)
    }
}

private struct ActiveTextDocumentCanvas: View {
    @ObservedObject var presentation: TextPresentationController
    @ObservedObject var document: EditableTextDocument
    @ObservedObject private var finder: TextDocumentFinder
    let allowsEditing: Bool
    let showsControls: Bool
    let chromeClearance: CGFloat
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
        showsControls: Bool,
        chromeClearance: CGFloat,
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
        self.showsControls = showsControls
        self.chromeClearance = chromeClearance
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
                sourceRevision: document.sourceRevision,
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
            .overlay(alignment: .trailing) {
                ObservedDocumentScrollbar(
                    indicator: presentation.scrollIndicator,
                    tone: .darkDocument,
                    topInset: 14,
                    bottomInset: 14,
                    onScrollToOffset: { presentation.scrollToVerticalOffset($0) }
                )
            }
            topBar
                .padding(.top, 13 + chromeClearance)
                .padding(.horizontal, 16)
        }
    }

    private var topBar: some View {
        HStack(alignment: .center, spacing: 8) {
            Spacer(minLength: 0)
            if finder.isVisible {
                TextDocumentFindBar(finder: finder)
                    .layoutPriority(1)
                if allowsEditing, showsControls {
                    documentControls
                        .padding(6)
                        .glassEffect(.regular.interactive(), in: Capsule())
                }
            } else if showsControls {
                utilityControls
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private var utilityControls: some View {
        HStack(spacing: 6) {
            Button(action: finder.open) {
                Image(systemName: "magnifyingglass")
                    .frame(width: 28, height: 28)
                    .contentShape(Circle())
            }
            .accessibilityLabel(OneViewL10n.string("text.find.accessibility"))
            .help(OneViewL10n.string("text.find"))

            if allowsEditing {
                utilitySeparator
                documentControls
            }
        }
        .buttonStyle(TextDocumentUtilityButtonStyle())
        .padding(.horizontal, 7)
        .padding(.vertical, 6)
        .glassEffect(.regular.interactive(), in: Capsule())
        .allowsWindowActivationEvents()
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
        .allowsWindowActivationEvents()
    }

    private var utilitySeparator: some View {
        Rectangle()
            .fill(Color.white.opacity(0.16))
            .frame(width: 1, height: 18)
            .padding(.horizontal, 2)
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

private struct TextDocumentUtilityButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.white)
            .opacity(isEnabled ? (configuration.isPressed ? 0.55 : 0.9) : 0.35)
    }
}

private extension TextPresentationController {
    var scrollIndicator: DocumentScrollIndicatorModel {
        surface.coordinator.scrollIndicator
    }

    func scrollToVerticalOffset(_ offsetY: CGFloat) {
        guard !surface.isInvalidated else { return }
        let webView = surface.webView
        let clamped = max(offsetY, 0)
        Task { @MainActor in
            _ = try? await webView.callAsyncJavaScript(
                "const s = document.querySelector('.cm-scroller'); if (s) s.scrollTop = offset;",
                arguments: ["offset": Double(clamped)],
                in: nil,
                contentWorld: .page
            )
        }
    }
}
