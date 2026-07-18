import Foundation
import PDFKit

/// Владелец жизненного цикла распарсенных PDF-документов: файл парсится один раз
/// на все страницы и размеры, рендер сериализуется внутри документа и остаётся
/// параллельным между документами. Изменение файла меняет отпечаток и запись.
final class PDFDocumentStore: @unchecked Sendable {
    private final class Entry {
        let document: PDFDocument
        let renderLock = NSLock()

        init(document: PDFDocument) {
            self.document = document
        }
    }

    private let lock = NSLock()
    private let cache = NSCache<NSString, Entry>()
    private var loads = 0

    init(countLimit: Int = 4) {
        cache.countLimit = countLimit
    }

    var documentLoads: Int {
        lock.lock()
        defer { lock.unlock() }
        return loads
    }

    func render<T>(_ url: URL, _ body: (PDFDocument) throws -> T) throws -> T {
        let entry = try entry(for: url)
        entry.renderLock.lock()
        defer { entry.renderLock.unlock() }
        return try body(entry.document)
    }

    private func entry(for url: URL) throws -> Entry {
        let key = FileContentFingerprint.make(for: url) as NSString
        lock.lock()
        if let cached = cache.object(forKey: key) {
            lock.unlock()
            return cached
        }
        lock.unlock()

        guard let document = PDFDocument(url: url) else {
            throw ImageDecodingError.unreadable
        }
        lock.lock()
        defer { lock.unlock() }
        if let winner = cache.object(forKey: key) {
            return winner
        }
        loads += 1
        let entry = Entry(document: document)
        cache.setObject(entry, forKey: key)
        return entry
    }
}
