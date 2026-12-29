import OneView
import SwiftUI

struct ViewerFileHeader: View {
    let viewer: ViewerModel
    let context: ViewerModel.VisibleFileContext?
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var systemColorScheme
    @State private var showsDetails = false
    let asset: ImageAsset
    let presentation: PreparedPresentation?
    var pdfControls: PDFReaderControls?

    private var usesAdaptiveDocumentChrome: Bool {
        if case .pdf = presentation { return true }
        return false
    }

    var body: some View {
        HStack(spacing: 8) {
            ViewerFileIdentityControl(
                showsDetails: $showsDetails,
                asset: asset,
                presentation: presentation
            )
            .frame(minWidth: 28, alignment: .leading)
            if case let .text(text) = presentation {
                TextDocumentSaveStatus(presentation: text)
            }
            if let pdfControls { pdfControls.inlineControls }
            if case let .text(text) = presentation {
                TextViewModeButton(pending: viewer.pending, presentation: text)
            }
            HStack(spacing: 0) {
                if let label = Self.compactPositionLabel(context: context) {
                    ViewThatFits(in: .horizontal) {
                        Text(label).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                            .padding(.trailing, 8).fixedSize()
                        Color.clear.frame(width: 0, height: 0)
                    }
                }
                fileMenu
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background { headerSurface }
        .overlay { headerBorder }
        .contentShape(Capsule())
        .pointerStyle(.default)
        .shadow(color: .black.opacity(usesAdaptiveDocumentChrome ? 0.06 : 0), radius: 3, x: 0, y: 1)
        .shadow(color: .black.opacity(usesAdaptiveDocumentChrome ? 0.12 : 0), radius: 12, x: 0, y: 4)
        .frame(maxWidth: 640, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 78)
        .padding(.trailing, 12)
        .padding(.top, 4)
        .environment(\.colorScheme, usesAdaptiveDocumentChrome ? systemColorScheme : .dark)
        .popover(isPresented: $showsDetails) {
            if let presentation { MediaDetailsPanel(asset: asset, presentation: presentation) }
        }
        .onChange(of: asset.presentationSessionID) { _, _ in
            showsDetails = false
        }
        .onChange(of: showsDetails) { _, isPresented in
            viewer.setTopChromeHold(.detailsPopover, active: isPresented)
        }
        .onDisappear {
            viewer.setTopChromeHold(.detailsPopover, active: false)
        }
    }

    @ViewBuilder
    private var headerBorder: some View {
        if usesAdaptiveDocumentChrome {
            Capsule()
                .stroke(Color.primary.opacity(0.11), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private var headerSurface: some View {
        if usesAdaptiveDocumentChrome {
            if reduceTransparency {
                Capsule().fill(Color(nsColor: .windowBackgroundColor))
            } else {
                Color.clear.glassEffect(
                    .regular.tint(Color(nsColor: .windowBackgroundColor).opacity(0.78)),
                    in: Capsule()
                )
            }
        } else {
            Color.clear.glassEffect(.regular, in: Capsule())
        }
    }

    private var fileMenu: some View {
        let actionsLabel = OneViewL10n.string("viewer.file_actions")
        return Menu {
            if let label = Self.positionLabel(context: context) { Text(label) }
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
            .help(actionsLabel)
            .accessibilityLabel(actionsLabel)
    }

    static func compactPositionLabel(context: ViewerModel.VisibleFileContext?) -> String? {
        guard let context, context.catalogCount > 1, let position = context.position else { return nil }
        return "\(position)/\(context.catalogCount)"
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
        .padding(.top, viewer.showsTopHeader ? 0 : 10)
        .environment(\.colorScheme, .dark)
        .accessibilityIdentifier("viewer.opening")
    }
}
