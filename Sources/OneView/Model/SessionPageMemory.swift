import Foundation

/// Память сессии просмотра: на какой странице пользователь оставил каждый
/// многостраничный файл. Живёт до закрытия приложения.
package final class SessionPageMemory {
    private var pages: [URL: Int] = [:]

    package init() {}

    package func remember(_ page: Int, for assetID: URL) {
        pages[assetID] = page
    }

    package func page(for assetID: URL) -> Int? {
        pages[assetID]
    }

    package func forget(_ assetID: URL) {
        pages[assetID] = nil
    }

    package func rename(from previousID: URL, to newID: URL) {
        pages[newID] = pages.removeValue(forKey: previousID)
    }
}
