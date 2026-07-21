import SwiftUI

struct MediaFileContextMenu: View {
    @EnvironmentObject private var viewer: ViewerModel
    let asset: ImageAsset
    let actions: MediaFileActionController
    let showDetails: () -> Void

    var body: some View {
        Button {
            actions.open(asset)
        } label: {
            Label("Открыть", systemImage: "arrow.up.forward.app")
        }

        Menu {
            ForEach(applications) { application in
                Button(application.name) {
                    actions.open(asset, with: application)
                }
            }
        } label: {
            Label("Открыть в приложении", systemImage: "app.badge")
        }
        .disabled(applications.isEmpty)

        Button {
            actions.reveal(asset)
        } label: {
            Label("Показать в Finder", systemImage: "finder")
        }

        Divider()

        Button {
            actions.copy(asset)
        } label: {
            Label("Копировать", systemImage: "doc.on.doc")
        }

        Button {
            actions.cut(asset)
        } label: {
            Label("Вырезать", systemImage: "scissors")
        }

        Button {
            actions.copyPath(asset)
        } label: {
            Label("Скопировать путь", systemImage: "link")
        }

        Divider()

        Button {
            actions.requestRename(asset, viewer: viewer)
        } label: {
            Label("Переименовать…", systemImage: "pencil")
        }
        .disabled(!viewer.canManageFile(asset))

        Button(role: .destructive) {
            actions.moveToTrash(asset, viewer: viewer)
        } label: {
            Label("Переместить в Корзину", systemImage: "trash")
        }
        .disabled(!viewer.canManageFile(asset))

        Divider()

        Button {
            showDetails()
        } label: {
            Label("Свойства", systemImage: "info.circle")
        }
    }

    private var applications: [MediaFileApplication] {
        actions.applications(for: asset)
    }
}
