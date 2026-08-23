import OneView
import SwiftUI

struct MediaFileContextMenu: View {
    @EnvironmentObject private var viewer: ViewerModel
    let asset: ImageAsset
    let actions: MediaFileActionController
    let showDetails: () -> Void

    var body: some View {
        let openOptions = actions.openOptions(for: asset)

        Button {
            actions.open(asset, using: openOptions)
        } label: {
            Label(OneViewL10n.string("context.open"), systemImage: "arrow.up.forward.app")
        }
        .disabled(openOptions.preferredApplication == nil)

        Menu {
            ForEach(openOptions.applications) { application in
                Button(application.name) {
                    actions.open(asset, with: application)
                }
            }
        } label: {
            Label(OneViewL10n.string("context.open_in_app"), systemImage: "app.badge")
        }
        .disabled(openOptions.applications.isEmpty)

        Button {
            actions.reveal(asset)
        } label: {
            Label(OneViewL10n.string("context.reveal"), systemImage: "finder")
        }

        Divider()

        Button {
            actions.copy(asset)
        } label: {
            Label(OneViewL10n.string("context.copy"), systemImage: "doc.on.doc")
        }

        Button {
            actions.cut(asset)
        } label: {
            Label(OneViewL10n.string("context.cut"), systemImage: "scissors")
        }

        Button {
            actions.copyPath(asset)
        } label: {
            Label(OneViewL10n.string("context.copy_path"), systemImage: "link")
        }

        Divider()

        Button {
            actions.requestRename(asset, viewer: viewer)
        } label: {
            Label(OneViewL10n.string("context.rename"), systemImage: "pencil")
        }
        .disabled(!viewer.canManageFile(asset))

        Button(role: .destructive) {
            actions.moveToTrash(asset, viewer: viewer)
        } label: {
            Label(OneViewL10n.string("context.trash"), systemImage: "trash")
        }
        .disabled(!viewer.canManageFile(asset))

        Divider()

        Button {
            showDetails()
        } label: {
            Label(OneViewL10n.string("context.properties"), systemImage: "info.circle")
        }
    }
}
