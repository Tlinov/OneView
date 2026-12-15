import CoreGraphics
import Foundation
@preconcurrency import PDFKit

/// One committed document owns the previews for its page rail. Content that
/// changed on disk cannot appear here before the reader accepts the reload.
@MainActor
final class PDFPageThumbnails {
    private final class Entry {
        let image: CGImage
        let demand: Int

        init(_ image: CGImage, demand: Int) {
            self.image = image
            self.demand = demand
        }
    }

    private let cache = NSCache<NSNumber, Entry>()
    private var pending: [Int: [Int: Task<CGImage?, Never>]] = [:]
    private let store: PDFDocumentStore
    private let url: URL
    private let fingerprint: String

    init(_ reader: PDFPresentationController) {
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
        cache.countLimit = 80
        cache.totalCostLimit = 32 * 1024 * 1024
    }

    func cached(at index: Int, demand: Int = 1) -> CGImage? {
        guard let entry = cache.object(forKey: NSNumber(value: index)), entry.demand >= demand else { return nil }
        return entry.image
    }

    func image(at index: Int, demand: Int, rotation: Int?) async -> CGImage? {
        if let image = cached(at: index, demand: demand) { return image }
        if let flight = pending[index]?.first(where: { $0.key >= demand }) {
            return await flight.value.value
        }
        let request = PassivePreviewRequest(
            url: url,
            itemIndex: index,
            maxPixelSize: demand,
            priority: .userInitiated
        )
        let task = Task<CGImage?, Never> { [store, fingerprint] in
            try? await store.render(request, expectedFingerprint: fingerprint, rotation: rotation).image
        }
        pending[index, default: [:]][demand] = task
        let rendered = await task.value
        guard pending[index]?[demand] == task else { return nil }
        pending[index]?[demand] = nil
        if pending[index]?.isEmpty == true { pending[index] = nil }
        if let larger = cached(at: index, demand: demand) { return larger }
        guard let rendered else { return nil }
        cache.setObject(
            Entry(rendered, demand: demand),
            forKey: NSNumber(value: index),
            cost: rendered.bytesPerRow * rendered.height
        )
        return rendered
    }

    func remove(at index: Int) {
        if let jobs = pending.removeValue(forKey: index) {
            for task in jobs.values {
                task.cancel()
            }
        }
        cache.removeObject(forKey: NSNumber(value: index))
    }

    func cancel() {
        for index in pending.keys {
            remove(at: index)
        }
        cache.removeAllObjects()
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
