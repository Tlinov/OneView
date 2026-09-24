import OneView
import SwiftUI

struct ViewerFileIdentityControl: View {
    @State private var showsDetails = false
    let asset: ImageAsset
    let presentation: PreparedPresentation?

    var body: some View {
        Button {
            MediaFileActionController.shared.reveal(asset)
        } label: {
            label
        }
        .buttonStyle(.plain)
        .contentShape(Capsule())
        .allowsWindowActivationEvents()
        .accessibilityLabel(OneViewL10n.string("viewer.reveal_file", asset.name))
        .accessibilityIdentifier("viewer.fileName")
        .help(OneViewL10n.string("menu.file.reveal"))
        .contextMenu {
            MediaFileContextMenu(
                asset: asset,
                actions: .shared,
                showDetails: { showsDetails = true }
            )
        }
        .popover(isPresented: $showsDetails, arrowEdge: .bottom) {
            if let presentation {
                MediaDetailsPanel(asset: asset, presentation: presentation)
            }
        }
    }

    private var label: some View {
        Text(asset.name)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.primary)
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(minHeight: 28)
    }
}
