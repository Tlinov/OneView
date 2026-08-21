import Foundation

enum FileCategory: String, CaseIterable, Codable {
    case images
    case pdf
    case video
    case text
}

enum FolderNavigationMode: String, CaseIterable, Codable {
    case systemAssignments
    case sameCategory
    case allSupported
}

struct FolderNavigationPolicy {
    let mode: FolderNavigationMode
    let selectedCategory: FileCategory?
    let assignedExtensions: Set<String>

    func includes(_ url: URL, category: FileCategory) -> Bool {
        guard category != selectedCategory else { return true }

        switch mode {
        case .systemAssignments:
            return assignedExtensions.contains(url.pathExtension.lowercased())
        case .sameCategory:
            return false
        case .allSupported:
            return true
        }
    }
}
