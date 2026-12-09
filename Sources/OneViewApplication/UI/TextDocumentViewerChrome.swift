import OneView
import SwiftUI

private let textFormattingLabelKeys = [
    TextDocumentFormattingCommand.paragraph: "text.format.paragraph",
    .heading1: "text.format.heading1",
    .heading2: "text.format.heading2",
    .heading3: "text.format.heading3",
    .bold: "text.format.bold",
    .italic: "text.format.italic",
    .strikethrough: "text.format.strikethrough",
    .inlineCode: "text.format.inline_code",
    .codeBlock: "text.format.code_block",
    .blockquote: "text.format.blockquote",
    .unorderedList: "text.format.unordered_list",
    .orderedList: "text.format.ordered_list",
    .taskList: "text.format.task_list",
]

struct TextDocumentViewerChrome: View {
    @ObservedObject var presentation: TextPresentationController
    let asset: ImageAsset
    @ObservedObject private var inputState: TextDocumentWebView

    init(presentation: TextPresentationController, asset: ImageAsset) {
        self.presentation = presentation
        self.asset = asset
        inputState = presentation.inputState
    }

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                actionBar
                    .padding(.bottom, 17)
            }
        }
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder
    private var actionBar: some View {
        if inputState.isEditingDocument, presentation.viewMode == .automatic, presentation.supportsMarkdownFormatting {
            markdownFormattingBar
        }
    }

    private var markdownFormattingBar: some View {
        HStack(spacing: 5) {
            headingMenu
            separator
            formattingButton(.bold, label: { Image(systemName: "bold") })
            formattingButton(.italic, label: { Image(systemName: "italic") })
            formattingButton(.strikethrough, label: { Image(systemName: "strikethrough") })
            separator
            codeMenu
            formattingButton(.blockquote, label: { Image(systemName: "text.quote") })
            listMenu
        }
        .buttonStyle(TextFormattingButtonStyle())
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .glassEffect(.regular.interactive(), in: Capsule())
        .fixedSize(horizontal: true, vertical: false)
        .allowsWindowActivationEvents()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(OneViewL10n.string("text.format.toolbar"))
    }

    private var headingMenu: some View {
        Menu {
            formatMenuItem(.paragraph, key: "text.format.paragraph")
            Divider()
            formatMenuItem(.heading1, key: "text.format.heading1")
            formatMenuItem(.heading2, key: "text.format.heading2")
            formatMenuItem(.heading3, key: "text.format.heading3")
        } label: {
            HStack(spacing: 3) {
                Text("H")
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .opacity(0.62)
            }
            .frame(minWidth: 34, minHeight: 28)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .accessibilityLabel(OneViewL10n.string("text.format.heading"))
    }

    private var codeMenu: some View {
        Menu {
            formatMenuItem(.inlineCode, key: "text.format.inline_code")
            formatMenuItem(.codeBlock, key: "text.format.code_block")
        } label: {
            HStack(spacing: 3) {
                Text("</>")
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .opacity(0.62)
            }
            .frame(minWidth: 48, minHeight: 28)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .accessibilityLabel(OneViewL10n.string("text.format.code"))
    }

    private var listMenu: some View {
        Menu {
            formatMenuItem(.unorderedList, key: "text.format.unordered_list")
            formatMenuItem(.orderedList, key: "text.format.ordered_list")
            formatMenuItem(.taskList, key: "text.format.task_list")
        } label: {
            HStack(spacing: 3) {
                Image(systemName: "list.bullet")
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .opacity(0.62)
            }
            .frame(minWidth: 42, minHeight: 28)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .accessibilityLabel(OneViewL10n.string("text.format.list"))
    }

    private func formattingButton(
        _ command: TextDocumentFormattingCommand,
        @ViewBuilder label: () -> some View
    ) -> some View {
        Button {
            presentation.applyFormatting(command)
        } label: {
            label()
                .frame(width: 29, height: 28)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(formattingLabel(command))
        .help(formattingLabel(command))
    }

    private func formatMenuItem(
        _ command: TextDocumentFormattingCommand,
        key: String
    ) -> some View {
        Button(OneViewL10n.string(key)) {
            presentation.applyFormatting(command)
        }
    }

    private var separator: some View {
        Rectangle()
            .fill(Color.white.opacity(0.16))
            .frame(width: 1, height: 20)
            .padding(.horizontal, 2)
    }

    private func formattingLabel(_ command: TextDocumentFormattingCommand) -> String {
        OneViewL10n.string(textFormattingLabelKeys[command] ?? "text.format.toolbar")
    }
}

struct TextViewModeButton: View {
    @EnvironmentObject private var viewer: ViewerModel
    @ObservedObject var presentation: TextPresentationController

    var body: some View {
        if presentation.offersTextViews {
            TextViewModeControl(
                showsSource: presentation.viewMode == .source,
                isEnabled: viewer.canToggleTextViewMode,
                toggle: viewer.toggleTextViewMode
            )
            .frame(width: 28, height: 28)
        }
    }
}

private struct TextViewModeControl: NSViewRepresentable {
    let showsSource: Bool
    let isEnabled: Bool
    let toggle: () -> Void

    final class Button: NSButton {
        var toggle: (() -> Void)?

        @objc func switchMode() {
            toggle?()
        }

        override func acceptsFirstMouse(for _: NSEvent?) -> Bool {
            true
        }

        override var alignmentRectInsets: NSEdgeInsets {
            .init()
        }
    }

    func makeNSView(context _: Context) -> Button {
        let button = Button()
        button.setButtonType(.momentaryChange)
        button.isBordered = false
        button.title = ""
        button.imagePosition = .imageOnly
        button.contentTintColor = .labelColor
        button.target = button
        button.action = #selector(Button.switchMode)
        button.setAccessibilityIdentifier("viewer.text.viewMode")
        return button
    }

    func updateNSView(_ button: Button, context _: Context) {
        let action = OneViewL10n.string(showsSource ? "text.view.show_reading" : "text.view_source")
        button.image = NSImage(systemSymbolName: showsSource ? "book" : "chevron.left.forwardslash.chevron.right",
                               accessibilityDescription: nil)
        button.toolTip = action
        button.setAccessibilityLabel(action)
        button.setAccessibilityValue(OneViewL10n.string(showsSource ? "text.view.source" : "text.view.reading"))
        button.isEnabled = isEnabled
        button.toggle = toggle
    }
}

struct TextDocumentFileActions: View {
    @EnvironmentObject private var viewer: ViewerModel
    @ObservedObject var document: EditableTextDocument

    var body: some View {
        Button(OneViewL10n.string("text.save"), action: viewer.saveTextDocument).disabled(!document.isModified)
        TextDocumentWordCount(document: document)
    }
}

/// The document's persistence state beside its name. A saved document shows
/// nothing; unsaved edits, an active save and a failed save stay visible and
/// actionable instead of hiding inside a menu.
struct TextDocumentSaveStatus: View {
    @ObservedObject var presentation: TextPresentationController

    var body: some View {
        if let document = presentation.document {
            TextDocumentSaveStatusButton(document: document)
        }
    }
}

/// Keeps the top HUD visible while a save failure requires user attention,
/// even when the viewer is otherwise in seamless auto-hide mode.
struct TextSaveFailureChromeHold: View {
    @ObservedObject var presentation: TextPresentationController

    var body: some View {
        if let document = presentation.document {
            TextSaveFailureChromeHoldObserver(document: document)
        }
    }
}

private struct TextSaveFailureChromeHoldObserver: View {
    @EnvironmentObject private var viewer: ViewerModel
    @ObservedObject var document: EditableTextDocument

    private var hasSaveFailure: Bool {
        if case .failed = document.saveState { return true }
        return false
    }

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onAppear {
                viewer.setTopChromeHold(.textSaveFailure, active: hasSaveFailure)
            }
            .onChange(of: hasSaveFailure) { _, isFailed in
                viewer.setTopChromeHold(.textSaveFailure, active: isFailed)
            }
            .onDisappear {
                viewer.setTopChromeHold(.textSaveFailure, active: false)
            }
    }
}

private struct TextDocumentSaveStatusButton: View {
    @EnvironmentObject private var viewer: ViewerModel
    @ObservedObject var document: EditableTextDocument

    var body: some View {
        switch document.saveState {
        case .saved:
            EmptyView()
        case .saving:
            ProgressView()
                .controlSize(.mini)
                .frame(width: 20, height: 20)
                .accessibilityLabel(OneViewL10n.string("text.save_document"))
        case .modified:
            saveButton(
                symbol: "circle.fill",
                size: 8,
                tint: .white.opacity(0.72),
                help: OneViewL10n.string("text.save")
            )
        case let .failed(message):
            saveButton(symbol: "exclamationmark.triangle.fill", size: 12, tint: .yellow, help: message)
        }
    }

    private func saveButton(symbol: String, size: CGFloat, tint: Color, help: String) -> some View {
        Button(action: viewer.saveTextDocument) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 20, height: 20)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(OneViewL10n.string("text.save_document"))
        .accessibilityValue(help)
        .accessibilityIdentifier("viewer.text.saveStatus")
        .allowsWindowActivationEvents()
    }
}

struct TextDocumentWordCount: View {
    @ObservedObject var document: EditableTextDocument

    var body: some View {
        Text(OneViewL10n.string("text.word_count", wordCount))
            .font(.system(size: 12, weight: .medium, design: .rounded))
            .foregroundStyle(.secondary)
            .monospacedDigit()
            .accessibilityLabel(OneViewL10n.string("text.word_count", wordCount))
    }

    private var wordCount: Int {
        Self.count(in: document.source)
    }

    nonisolated static func count(in source: String) -> Int {
        source.split(whereSeparator: \Character.isWhitespace).count
    }
}

private struct TextFormattingButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.white)
            .opacity(isEnabled ? (configuration.isPressed ? 0.52 : 0.9) : 0.26)
    }
}
