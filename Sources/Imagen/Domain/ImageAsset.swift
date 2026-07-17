import Foundation

struct ImageAsset: Identifiable, Equatable {
    let url: URL

    var id: URL {
        url
    }

    var name: String {
        url.lastPathComponent
    }
}
