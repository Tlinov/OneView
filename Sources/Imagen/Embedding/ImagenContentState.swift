import Foundation

public enum ImagenContentMode: String, Sendable {
    case preview
    case read
    case edit
}

public enum ImagenContentState: Equatable, Sendable {
    case empty
    case loading(URL)
    case ready(URL)
    case failed(URL, String)
}
