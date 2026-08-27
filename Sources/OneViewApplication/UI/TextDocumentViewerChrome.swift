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
    @EnvironmentObject private var viewer: ViewerModel
    @ObservedObject var presentation: TextPresentationController
    let asset: ImageAsset

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                ViewerFileIdentityControl(
                    asset: asset,
                    presentation: .text(presentation),
                    appearance: .centeredTitle
                )
                .padding(.top, 12)
                .padding(.horizontal, 118)
                Spacer(minLength: 0)
            }

            VStack(spacing: 0) {
                Spacer(minLength: 0)
                actionBar
                    .padding(.bottom, 17)
            }

            if let document = presentation.document {
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    HStack {
                        Spacer(minLength: 0)
                        TextDocumentWordCount(document: document)
                    }
                    .padding(.trailing, 20)
                    .padding(.bottom, 22)
                }
            }
        }
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder
    private var actionBar: some View {
        if presentation.supportsMarkdownFormatting {
            markdownFormattingBar
        } else {
            sourceNavigationBar
        }
    }

    private var markdownFormattingBar: some View {
        HStack(spacing: 5) {
            if viewer.canShowPrevious {
                previousButton
                separator
            }
            headingMenu
            separator
            formattingButton(.bold, label: { Image(systemName: "bold") })
            formattingButton(.italic, label: { Image(systemName: "italic") })
            formattingButton(.strikethrough, label: { Image(systemName: "strikethrough") })
            separator
            codeMenu
            formattingButton(.blockquote, label: { Image(systemName: "text.quote") })
            listMenu
            if viewer.canShowNext {
                separator
                nextButton
            }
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

    private var sourceNavigationBar: some View {
        HStack(spacing: 8) {
            previousButton
            separator
            Text(presentation.document?.format.displayName ?? OneViewL10n.string("text.document"))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(0.72))
                .padding(.horizontal, 4)
            separator
            nextButton
        }
        .buttonStyle(TextFormattingButtonStyle())
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .glassEffect(.regular.interactive(), in: Capsule())
        .fixedSize(horizontal: true, vertical: false)
        .allowsWindowActivationEvents()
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

    private var previousButton: some View {
        Button(action: viewer.showPrevious) {
            Image(systemName: "chevron.left")
                .frame(width: 27, height: 28)
        }
        .disabled(!viewer.canShowPrevious)
        .accessibilityLabel(OneViewL10n.string("viewer.previous_file"))
    }

    private var nextButton: some View {
        Button(action: viewer.showNext) {
            Image(systemName: "chevron.right")
                .frame(width: 27, height: 28)
        }
        .disabled(!viewer.canShowNext)
        .accessibilityLabel(OneViewL10n.string("viewer.next_file"))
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

struct TextDocumentWordCount: View {
    @ObservedObject var document: EditableTextDocument

    var body: some View {
        Text(wordCount, format: .number)
            .font(.system(size: 12, weight: .medium, design: .rounded))
            .foregroundStyle(.white.opacity(0.34))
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
