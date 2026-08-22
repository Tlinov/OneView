import Foundation

/// Память сессии просмотра: на какой странице пользователь оставил каждый
/// многостраничный файл. Живёт до закрытия приложения.
final class SessionPageMemory {
    private var pages: [URL: Int] = [:]

    func remember(_ page: Int, for assetID: URL) {
        pages[assetID] = page
    }

    func page(for assetID: URL) -> Int? {
        pages[assetID]
    }

    func forget(_ assetID: URL) {
        pages[assetID] = nil
    }

    func rename(from previousID: URL, to newID: URL) {
        pages[newID] = pages.removeValue(forKey: previousID)
    }
}
