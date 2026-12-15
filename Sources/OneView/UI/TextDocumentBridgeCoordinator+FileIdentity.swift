import Foundation

extension TextDocumentBridgeCoordinator {
    func acceptRenamedURL(from previousURL: URL, to renamedURL: URL) {
        let previousURL = previousURL.standardizedFileURL
        let renamedURL = renamedURL.standardizedFileURL
        if loadedDocumentURL == previousURL {
            loadedDocumentURL = renamedURL
            loadedBaseURL = renamedURL.deletingLastPathComponent()
        }
        viewportTransition.acceptRenamedURL(from: previousURL, to: renamedURL)
    }
}
