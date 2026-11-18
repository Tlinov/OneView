import OneView
import SwiftUI

struct ViewerFileHeader: View {
    @EnvironmentObject private var viewer: ViewerModel
    @State private var showsDetails = false
    let asset: ImageAsset
    let presentation: PreparedPresentation?
    var pdfControls: PDFReaderControls?

    var body: some View {
        HStack(spacing: 8) {
            ViewerFileIdentityControl(asset: asset, presentation: presentation)
                .frame(minWidth: 28, alignment: .leading)
            if let pdfControls { pdfControls.inlineControls }
            if case let .text(text) = presentation {
                TextViewModePicker(presentation: text)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    if let label = Self.positionLabel(context: viewer.visibleFileContext) {
                        Text(label).font(.caption).foregroundStyle(.secondary).monospacedDigit().fixedSize()
                    }
                    fileMenu
                }
                fileMenu
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .fixedSize(horizontal: false, vertical: true)
        .glassEffect(.regular.interactive(), in: Capsule())
        .frame(maxWidth: 640, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 80)
        .padding(.trailing, 12)
        .padding(.top, 10)
        .environment(\.colorScheme, .dark)
        .popover(isPresented: $showsDetails) {
            if let presentation { MediaDetailsPanel(asset: asset, presentation: presentation) }
        }
    }

    private var fileMenu: some View {
        Menu {
            if let label = Self.positionLabel(context: viewer.visibleFileContext) { Text(label) }
            if let pdfControls {
                pdfControls.actions
                Divider()
            }
            if case let .text(text) = presentation {
                Button(OneViewL10n.string("text.find")) { text.openFind() }
                if let document = text.document { TextDocumentFileActions(document: document) }
                Divider()
            }
            MediaFileContextMenu(asset: asset, actions: .shared, showDetails: { showsDetails = true })
        } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help(OneViewL10n.string("viewer.file_actions"))
            .accessibilityLabel(OneViewL10n.string("viewer.file_actions"))
    }

    static func positionLabel(context: ViewerModel.VisibleFileContext?) -> String? {
        guard let context, context.catalogCount > 1, let position = context.position else { return nil }
        return OneViewL10n.string("viewer.file_position", position, context.catalogCount)
    }
}

struct ViewerOpeningStatus: View {
    @ObservedObject var viewer: ViewerModel
    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(OneViewL10n.string("viewer.opening")).font(.caption).foregroundStyle(.secondary)
            Button(OneViewL10n.string("common.cancel")) { viewer.cancelOpening() }
                .buttonStyle(.plain).font(.caption)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .glassEffect(.regular.interactive(), in: Capsule())
        .padding(.top, viewer.showsChrome ? 0 : 10)
        .environment(\.colorScheme, .dark)
        .accessibilityIdentifier("viewer.opening")
    }
}
