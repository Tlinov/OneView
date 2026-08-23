import Foundation

package enum FileCategory: String, CaseIterable, Codable {
    case images
    case pdf
    case video
    case text
}

package enum FolderNavigationMode: String, CaseIterable, Codable {
    case systemAssignments
    case sameCategory
    case allSupported
}

package struct FolderNavigationPolicy {
    package let mode: FolderNavigationMode
    package let selectedCategory: FileCategory?
    package let assignedExtensions: Set<String>

    package func includes(_ url: URL, category: FileCategory) -> Bool {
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
