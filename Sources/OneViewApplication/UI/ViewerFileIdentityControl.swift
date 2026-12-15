import OneView
import SwiftUI

struct ViewerFileIdentityControl: View {
    @Binding var showsDetails: Bool
    let asset: ImageAsset
    let presentation: PreparedPresentation?

    var body: some View {
        Text(asset.name)
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(.primary)
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(height: 28)
            .contentShape(Rectangle())
            .accessibilityIdentifier("viewer.fileName")
            .help(asset.name)
            .contextMenu {
                MediaFileContextMenu(
                    asset: asset,
                    actions: .shared,
                    showDetails: { showsDetails = true }
                )
            }
    }
}
