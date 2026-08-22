import Foundation

public enum OneViewContentMode: String, Sendable {
    case preview
    case read
    case edit
}

public enum OneViewContentState: Equatable, Sendable {
    case empty
    case loading(URL)
    case ready(URL)
    case failed(URL, String)
}
