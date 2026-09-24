import OneView
import SwiftUI

struct ViewerFileHeader: View {
    @EnvironmentObject private var viewer: ViewerModel
    @State private var showsDetails = false
    let asset: ImageAsset
    let presentation: PreparedPresentation?

    var body: some View {
        HStack(spacing: 10) {
            ViewerFileIdentityControl(asset: asset, presentation: presentation)
                .frame(maxWidth: .infinity, alignment: .leading)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    if case let .text(text) = presentation, let document = text.document {
                        TextDocumentWordCount(document: document)
                    }
                    if let label = Self.positionLabel(context: viewer.visibleFileContext) {
                        Text(label).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                    fileMenu
                }
                fileMenu
            }
        }
        .padding(.leading, 80)
        .padding(.trailing, 12)
        .frame(height: 44)
        .background(.bar)
        .popover(isPresented: $showsDetails) {
            if let presentation { MediaDetailsPanel(asset: asset, presentation: presentation) }
        }
    }

    private var fileMenu: some View {
        Menu {
            if let label = Self.positionLabel(context: viewer.visibleFileContext) { Text(label) }
            MediaFileContextMenu(asset: asset, actions: .shared, showDetails: { showsDetails = true })
        } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).fixedSize()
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
            Spacer()
            Button(OneViewL10n.string("common.cancel")) { viewer.cancelOpening() }
                .buttonStyle(.plain).font(.caption)
        }
        .padding(.horizontal, 12).frame(height: 30).background(.bar)
        .accessibilityIdentifier("viewer.opening")
    }
}
