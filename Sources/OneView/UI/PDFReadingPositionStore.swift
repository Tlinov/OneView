import Foundation

struct PDFReadingPosition: Codable, Equatable {
    let pageIndex: Int
    let normalizedX: Double
    let normalizedY: Double
    let scale: Double

    var isValid: Bool {
        pageIndex >= 0 && normalizedX.isFinite && normalizedY.isFinite && (0 ... 1).contains(normalizedX)
            && (0 ... 1).contains(normalizedY) && scale.isFinite && scale > 0 && scale <= 64
    }
}

/// A bounded, local MRU. Fingerprints prevent a changed file inheriting old content's position.
@MainActor
package final class PDFReadingPositionStore {
    package static let shared = PDFReadingPositionStore()
    private struct Entry: Codable, Equatable {
        let url: URL
        let fingerprint: String
        let renameIdentity: String?
        let position: PDFReadingPosition
    }

    private let defaults: UserDefaults
    private let key = "pdf.readingPositions.v1"
    private let limit = 100
    private var entries: [Entry]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        entries = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
        entries = Array(entries.filter(\.position.isValid).prefix(limit))
    }

    func position(for url: URL, fingerprint: String) -> PDFReadingPosition? {
        let url = url.standardizedFileURL
        return entries.first { $0.url == url && $0.fingerprint == fingerprint }?.position
    }

    func remember(_ position: PDFReadingPosition, for url: URL, fingerprint: String) {
        guard position.isValid else { return }
        let current = FileContentFingerprint.identity(for: url)
        guard current.fingerprint == fingerprint else { return }
        let entry = Entry(
            url: url.standardizedFileURL,
            fingerprint: fingerprint,
            renameIdentity: current.metadata?.renameStableIdentity,
            position: position
        )
        // Scroll settling, closing and termination can all report the same position.
        guard entries.first != entry else { return }
        entries.removeAll { $0.url == entry.url }
        entries.insert(entry, at: 0)
        if entries.count > limit { entries.removeLast() }
        persist()
    }

    package func forget(_ url: URL) {
        let url = url.standardizedFileURL
        let previousCount = entries.count
        entries.removeAll { $0.url == url }
        if entries.count != previousCount { persist() }
    }

    package func rename(from source: URL, to destination: URL) {
        let source = source.standardizedFileURL
        guard let entry = entries.first(where: { $0.url == source }) else { return }
        let destination = destination.standardizedFileURL
        entries.removeAll { $0.url == source || $0.url == destination }
        // Validate the rename against the same stat that supplies the new fingerprint.
        let current = FileContentFingerprint.identity(for: destination)
        guard let identity = entry.renameIdentity,
              identity == current.metadata?.renameStableIdentity
        else {
            persist()
            return
        }
        entries.insert(Entry(
            url: destination,
            fingerprint: current.fingerprint,
            renameIdentity: identity,
            position: entry.position
        ), at: 0)
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(entries) { defaults.set(data, forKey: key) }
    }
}
