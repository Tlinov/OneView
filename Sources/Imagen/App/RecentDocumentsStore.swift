import Foundation

/// Недавно открытые файлы: короткий список для меню «Открыть недавние»,
/// переживающий перезапуск приложения.
@MainActor
final class RecentDocumentsStore {
    static let shared = RecentDocumentsStore()

    private static let storageKey = "imagen.recent-documents"
    private static let capacity = 10

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var urls: [URL] {
        let paths = defaults.stringArray(forKey: Self.storageKey) ?? []
        return paths.compactMap { path in
            let url = URL(fileURLWithPath: path)
            return FileManager.default.fileExists(atPath: url.path) ? url : nil
        }
    }

    func note(_ url: URL) {
        let path = url.standardizedFileURL.path
        var paths = defaults.stringArray(forKey: Self.storageKey) ?? []
        paths.removeAll { $0 == path }
        paths.insert(path, at: 0)
        defaults.set(Array(paths.prefix(Self.capacity)), forKey: Self.storageKey)
    }
}
