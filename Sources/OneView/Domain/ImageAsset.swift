import Foundation

struct ImageAsset: Identifiable, Equatable {
    let url: URL
    let presentationSessionID: UUID

    init(url: URL, presentationSessionID: UUID = UUID()) {
        self.url = url
        self.presentationSessionID = presentationSessionID
    }

    var id: URL {
        url
    }

    var name: String {
        url.lastPathComponent
    }

    func moved(to url: URL) -> ImageAsset {
        ImageAsset(url: url, presentationSessionID: presentationSessionID)
    }

    static func == (lhs: ImageAsset, rhs: ImageAsset) -> Bool {
        lhs.url == rhs.url
    }
}
