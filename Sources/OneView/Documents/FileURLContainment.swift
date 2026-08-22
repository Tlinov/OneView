import Foundation

extension URL {
    func isSameOrDescendant(of directory: URL) -> Bool {
        let root = directory.pathComponents
        let target = pathComponents
        guard target.count >= root.count else { return false }
        return target.prefix(root.count).elementsEqual(root)
    }
}
