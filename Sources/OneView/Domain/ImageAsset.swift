import Foundation

package struct ImageAsset: Identifiable, Equatable {
    package let url: URL
    package let presentationSessionID: UUID

    package init(url: URL, presentationSessionID: UUID = UUID()) {
        self.url = url.standardizedFileURL
        self.presentationSessionID = presentationSessionID
    }

    package var id: URL {
        url
    }

    package var name: String {
        url.lastPathComponent
    }

    package func moved(to url: URL) -> ImageAsset {
        ImageAsset(url: url, presentationSessionID: presentationSessionID)
    }

    package static func == (lhs: ImageAsset, rhs: ImageAsset) -> Bool {
        lhs.url == rhs.url
    }
}
