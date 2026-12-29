import CoreGraphics
import Foundation
@preconcurrency import PDFKit

/// One committed document owns the previews for its page rail. Content that
/// changed on disk cannot appear here before the reader accepts the reload.
@MainActor
final class PDFPageThumbnails {
    private typealias ArtifactID = PresentationMemoryBudget.ArtifactID
    private typealias Work = SharedPresentationWork<PassivePreviewArtifact>

    private struct Entry {
        let id: ArtifactID
        let image: CGImage
        let demand: Int
        var cost: Int {
            image.bytesPerRow * image.height
        }
    }

    private let owner = UUID()
    private let budget: PresentationMemoryBudget
    private let byteLimit = 32 * 1024 * 1024
    private var cache: [Int: Entry] = [:]
    private var recency: [Int] = []
    private var retainedBytes = 0
    private var retired = false
    private var admitting: Set<ArtifactID> = []
    private var pending: [Int: [Int: Work]] = [:]
    private let store: PDFDocumentStore
    private let url: URL
    private let fingerprint: String

    init(_ reader: PDFPresentationController) {
        budget = reader.memoryBudget
        url = reader.url
        fingerprint = reader.sourceFingerprint
        // Never expose an unlocked document to the shared passive preview store.
        store = PDFDocumentStore(
            documentLoader: { [password = reader.unlockedPassword] url in
                guard let document = PDFDocument(url: url) else { return nil }
                if document.isLocked, let password { _ = document.unlock(withPassword: password) }
                return document
            },
            memoryBudget: reader.memoryBudget,
            memoryPolicy: reader.memoryPolicy
        )
    }

    deinit {
        guard !retired else { return }
        Task { [budget, owner] in await budget.retireOwner(owner) }
    }

    func cached(at index: Int, demand: Int = 1) -> CGImage? {
        guard let entry = cache[index], entry.demand >= demand else { return nil }
        return entry.image
    }

    func image(at index: Int, demand: Int, rotation: Int?) async -> CGImage? {
        guard !retired, !Task.isCancelled else { return nil }
        if let entry = cache[index], entry.demand >= demand {
            if recency.last != index {
                recency.removeAll { $0 == index }
                recency.append(index)
                await budget.touch(entry.id)
            }
            return entry.image
        }
        if let flight = pending[index]?.first(where: { $0.key >= demand && !$0.value.isCancelled }) {
            return try? await flight.value.value().image
        }
        let request = PassivePreviewRequest(
            url: url,
            itemIndex: index,
            maxPixelSize: demand,
            priority: .userInitiated
        )
        let task = Work { [weak self, budget, store, fingerprint] in
            try await budget.withManagedWork(priority: .passive) { [weak self] token in
                let result = try await store.render(request, expectedFingerprint: fingerprint, rotation: rotation)
                try Task.checkCancellation()
                try await self?.retain(result, demand: demand, token: token)
                return result
            }
        }
        pending[index, default: [:]][demand] = task
        let rendered = try? await task.value()
        guard pending[index]?[demand] === task else { return nil }
        pending[index]?[demand] = nil
        if pending[index]?.isEmpty == true { pending[index] = nil }
        return cached(at: index, demand: demand) ?? rendered?.image
    }

    private func retain(
        _ result: PassivePreviewArtifact,
        demand: Int,
        token: PresentationMemoryBudget.WorkToken
    ) async throws {
        try Task.checkCancellation()
        let index = result.itemIndex
        let id = ArtifactID(owner: owner, key: UUID().uuidString)
        let entry = Entry(id: id, image: result.image, demand: demand)
        guard entry.cost <= byteLimit, cached(at: index, demand: demand) == nil else { return }
        // Admission can suspend while evictions run. A pressure callback may
        // retire this exact offer before it ever becomes visible to the rail.
        admitting.insert(id)
        let accepted = await budget.admitArtifact(
            id, cost: entry.cost, retention: .passive, workToken: token
        ) { [weak self] in
            await self?.evicted(id, at: index)
        }
        let current = admitting.remove(id) != nil
        guard accepted, current else { return }
        guard !retired, !Task.isCancelled, cached(at: index, demand: demand) == nil else {
            await budget.removeArtifact(id)
            return
        }
        dropEntry(at: index)
        while let oldest = recency.first, cache.count >= 80 || retainedBytes + entry.cost > byteLimit {
            dropEntry(at: oldest)
        }
        cache[index] = entry
        retainedBytes += entry.cost
        recency.append(index)
    }

    private func evicted(_ id: ArtifactID, at index: Int) {
        admitting.remove(id)
        if cache[index]?.id == id { dropEntry(at: index, retire: false) }
    }

    private func dropEntry(at index: Int, retire: Bool = true) {
        guard let entry = cache.removeValue(forKey: index) else { return }
        retainedBytes -= entry.cost
        recency.removeAll { $0 == index }
        if retire { Task { [budget, id = entry.id] in await budget.removeArtifact(id) } }
    }

    func remove(at index: Int) {
        if let jobs = pending.removeValue(forKey: index) {
            for task in jobs.values {
                task.cancel()
            }
        }
        dropEntry(at: index)
    }

    func cancel() {
        guard !retired else { return }
        retired = true
        for jobs in pending.values {
            for task in jobs.values {
                task.cancel()
            }
        }
        pending.removeAll()
        cache.removeAll()
        recency.removeAll()
        retainedBytes = 0
        Task { [budget, owner] in await budget.retireOwner(owner) }
    }
}

package extension PDFPresentationController {
    func cachedThumbnail(at index: Int) -> CGImage? {
        thumbnails?.cached(at: index)
    }

    func asyncThumbnail(at index: Int, maxPixelSize: Int = 296) async -> CGImage? {
        guard !isInvalidated, !Task.isCancelled, (0 ..< pageCount).contains(index) else { return nil }
        let owner = thumbnails ?? PDFPageThumbnails(self)
        thumbnails = owner
        let rotation = pageRotations[index]
        let image = await owner.image(at: index, demand: max(1, maxPixelSize), rotation: rotation)
        guard !Task.isCancelled, owner === thumbnails, rotation == pageRotations[index] else { return nil }
        return image
    }

    internal func resetThumbnails() {
        thumbnails?.cancel()
        thumbnails = nil
        thumbnailRevision &+= 1
    }
}
