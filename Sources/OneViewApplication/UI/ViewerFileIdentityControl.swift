import OneView
import SwiftUI

struct ViewerFileIdentityControl: View {
    enum Appearance {
        case bottomBar
        case centeredTitle
    }

    @State private var showsDetails = false
    let asset: ImageAsset
    let presentation: PreparedPresentation?
    let appearance: Appearance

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

    @ViewBuilder
    private var label: some View {
        switch appearance {
        case .bottomBar:
            Text(asset.name)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.leading, 4)
                .padding(.trailing, 3)
                .frame(maxWidth: 220, minHeight: 26, alignment: .leading)
        case .centeredTitle:
            Text(asset.name)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white.opacity(0.72))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 320, minHeight: 28)
        }
    }
}

struct ViewerCenteredFileTitle: View {
    let asset: ImageAsset
    let presentation: PreparedPresentation?

    var body: some View {
        ViewerFileIdentityControl(
            asset: asset,
            presentation: presentation,
            appearance: .centeredTitle
        )
        .padding(.top, 12)
        .padding(.horizontal, 118)
    }
}
