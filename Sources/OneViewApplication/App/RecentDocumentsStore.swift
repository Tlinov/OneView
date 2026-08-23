import Foundation
import OneView

/// Недавно открытые файлы: короткий список для меню «Открыть недавние»,
/// переживающий перезапуск приложения.
@MainActor
final class RecentDocumentsStore {
    static let shared = RecentDocumentsStore()

    private static let storageKey = "oneview.recent-documents"
    private static let capacity = 10

    private let defaults: UserDefaults
    private var paths: [String]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        paths = defaults.stringArray(forKey: Self.storageKey) ?? []
    }

    var urls: [URL] {
        paths.map { URL(fileURLWithPath: $0) }
    }

    func note(_ url: URL) {
        let path = url.standardizedFileURL.path
        paths.removeAll { $0 == path }
        paths.insert(path, at: 0)
        paths = Array(paths.prefix(Self.capacity))
        defaults.set(paths, forKey: Self.storageKey)
    }
}
