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
    private struct Entry: Codable {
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
        entries.first { $0.url == url.standardizedFileURL && $0.fingerprint == fingerprint }?.position
    }

    func remember(_ position: PDFReadingPosition, for url: URL, fingerprint: String) {
        guard position.isValid, fingerprint == FileContentFingerprint.make(for: url) else { return }
        let url = url.standardizedFileURL
        entries.removeAll { $0.url == url }
        entries.insert(
            Entry(
                url: url,
                fingerprint: fingerprint,
                renameIdentity: FileContentFingerprint.renameStableIdentity(for: url),
                position: position
            ),
            at: 0
        )
        entries = Array(entries.prefix(limit))
        persist()
    }

    package func forget(_ url: URL) {
        entries.removeAll { $0.url == url.standardizedFileURL }
        persist()
    }

    package func rename(from source: URL, to destination: URL) {
        guard let entry = entries.first(where: { $0.url == source.standardizedFileURL }) else { return }
        entries.removeAll { $0.url == source.standardizedFileURL || $0.url == destination.standardizedFileURL }
        guard let identity = entry.renameIdentity,
              identity == FileContentFingerprint.renameStableIdentity(for: destination)
        else {
            persist()
            return
        }
        entries.insert(Entry(
            url: destination.standardizedFileURL,
            fingerprint: FileContentFingerprint.make(for: destination),
            renameIdentity: identity,
            position: entry.position
        ), at: 0)
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(entries) { defaults.set(data, forKey: key) }
    }
}
