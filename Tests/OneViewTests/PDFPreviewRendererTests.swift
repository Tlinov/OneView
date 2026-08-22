import CoreGraphics
import Foundation
@testable import OneView
import PDFKit
import Testing

struct PDFPreviewRendererTests {
    @Test func decodesRequestedPage() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-pages-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: url) }

        let consumer = try #require(CGDataConsumer(url: url as CFURL))
        var mediaBox = CGRect(x: 0, y: 0, width: 400, height: 300)
        let context = try #require(CGContext(consumer: consumer, mediaBox: &mediaBox, nil))
        for color in [CGColor(gray: 0.2, alpha: 1), CGColor(gray: 0.8, alpha: 1)] {
            context.beginPDFPage(nil)
            context.setFillColor(color)
            context.fill(mediaBox)
            context.endPDFPage()
        }
        context.closePDF()

        let decoded = try await PDFPreviewRenderer().render(url, itemIndex: 1, maxPixelSize: 800)

        #expect(decoded.itemIndex == 1)
        #expect(decoded.itemCount == 2)
        #expect(decoded.image.width > 0)
    }

    @Test func rejectsNonPDFExtensionBeforeOpeningDocument() async {
        let url = URL(fileURLWithPath: "/tmp/oneview-not-a-pdf.png")

        await #expect(throws: PresentationPreparationError.unsupported) {
            _ = try await PDFPreviewRenderer().render(url, itemIndex: 0, maxPixelSize: 800)
        }
    }

    @Test func rotatedPagePublishesAndRendersItsDisplayedOrientation() async throws {
        let sourceURL = try makePDF(pages: 1)
        defer { try? FileManager.default.removeItem(at: sourceURL) }
        let rotatedURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-rotated-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: rotatedURL) }
        let document = try #require(PDFDocument(url: sourceURL))
        let page = try #require(document.page(at: 0))
        page.rotation = 90
        #expect(document.write(to: rotatedURL))

        let decoded = try await PDFPreviewRenderer().render(
            rotatedURL,
            itemIndex: 0,
            maxPixelSize: 800
        )

        #expect(decoded.sourceGeometry == .points(CGSize(width: 300, height: 400)))
        #expect(decoded.image.width == 600)
        #expect(decoded.image.height == 800)
    }

    @Test func parsesTheDocumentOnceAcrossPagesAndZoomLevels() async throws {
        let url = try makePDF(pages: 2)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = PDFDocumentStore()
        let decoder = PDFPreviewRenderer(store: store)

        _ = try await decoder.render(url, itemIndex: 0, maxPixelSize: 800)
        _ = try await decoder.render(url, itemIndex: 1, maxPixelSize: 800)
        _ = try await decoder.render(url, itemIndex: 0, maxPixelSize: 4096)

        #expect(store.documentLoads == 1)
    }

    @Test func processBudgetEvictionDropsTheParsedPassiveDocument() async throws {
        let url = try makePDF(pages: 2)
        defer { try? FileManager.default.removeItem(at: url) }
        let budget = PresentationResourceBudget(maximumBytes: 1024 * 1024)
        let store = PDFDocumentStore(resourceBudget: budget)

        _ = try await store.render(url) { $0.pageCount }
        _ = try await store.render(url) { $0.pageCount }
        #expect(store.documentLoads == 1)

        await budget.handleMemoryPressure()
        _ = try await store.render(url) { $0.pageCount }

        #expect(store.documentLoads == 2)
    }

    @Test func coalescesConcurrentColdDocumentLoads() async throws {
        let url = try makePDF(pages: 2)
        defer { try? FileManager.default.removeItem(at: url) }
        let loader = BlockingPDFDocumentLoader()
        let store = PDFDocumentStore(documentLoader: loader.load)

        let first = Task.detached {
            try await store.render(url) { $0.pageCount }
        }
        #expect(loader.waitUntilFirstLoadStarts())

        let second = Task.detached {
            try await store.render(url) { $0.pageCount }
        }
        let duplicateLoadStarted = loader.waitForDuplicateLoad()
        loader.releaseLoads()

        #expect(try await first.value == 2)
        #expect(try await second.value == 2)
        #expect(!duplicateLoadStarted)
        #expect(loader.loadCount == 1)
        #expect(store.documentLoads == 1)
    }

    @Test func coalescesConcurrentColdDocumentFailures() async throws {
        let url = try makePDF(pages: 1)
        defer { try? FileManager.default.removeItem(at: url) }
        let loader = BlockingPDFDocumentLoader(returnsDocument: false)
        let store = PDFDocumentStore(documentLoader: loader.load)

        let first = Task.detached {
            try await store.render(url) { $0.pageCount }
        }
        #expect(loader.waitUntilFirstLoadStarts())

        let second = Task.detached {
            try await store.render(url) { $0.pageCount }
        }
        let duplicateLoadStarted = loader.waitForDuplicateLoad()
        loader.releaseLoads()

        await #expect(throws: PresentationPreparationError.unreadable) {
            try await first.value
        }
        await #expect(throws: PresentationPreparationError.unreadable) {
            try await second.value
        }
        #expect(!duplicateLoadStarted)
        #expect(loader.loadCount == 1)
        #expect(store.documentLoads == 0)
    }

    @Test func cancelledColdLoadWaiterReturnsBeforeTheSharedParseCompletes() async throws {
        let url = try makePDF(pages: 1)
        defer { try? FileManager.default.removeItem(at: url) }
        let loader = BlockingPDFDocumentLoader()
        let store = PDFDocumentStore(documentLoader: loader.load)
        let leader = Task.detached {
            try await store.render(url) { $0.pageCount }
        }
        #expect(loader.waitUntilFirstLoadStarts())

        let started = PDFRenderStartProbe()
        let completed = PDFTaskCompletionProbe()
        let waiter = Task.detached {
            started.recordStart()
            defer { completed.recordCompletion() }
            return try await store.render(url) { $0.pageCount }
        }
        #expect(started.waitUntilStarted())
        try await Task.sleep(for: .milliseconds(20))

        waiter.cancel()

        let cancelledBeforeParseCompleted = completed.waitUntilCompleted()
        #expect(cancelledBeforeParseCompleted)
        loader.releaseLoads()
        await #expect(throws: CancellationError.self) {
            try await waiter.value
        }
        #expect(try await leader.value == 1)
    }

    @Test func cancelledRenderWaiterNeverEntersTheExpensiveRenderBody() async throws {
        let url = try makePDF(pages: 1)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = PDFDocumentStore()
        _ = try await store.render(url) { $0.pageCount }
        let holder = BlockingPDFRender()
        let cancelledBody = PDFRenderCallProbe()

        let activeRender = Task.detached {
            try await store.render(url) { _ in holder.hold() }
        }
        #expect(holder.waitUntilHeld())

        let waiterStart = PDFRenderStartProbe()
        let waiterCompletion = PDFTaskCompletionProbe()
        let cancelledRender = Task.detached {
            waiterStart.recordStart()
            defer { waiterCompletion.recordCompletion() }
            return try await store.render(url) { _ in cancelledBody.recordCall() }
        }
        #expect(waiterStart.waitUntilStarted())
        try await Task.sleep(for: .milliseconds(20))
        cancelledRender.cancel()

        let cancelledBeforeActiveRenderCompleted = waiterCompletion.waitUntilCompleted()
        #expect(cancelledBeforeActiveRenderCompleted)
        holder.release()
        await #expect(throws: CancellationError.self) {
            try await cancelledRender.value
        }
        try await activeRender.value
        #expect(cancelledBody.callCount == 0)
    }

    @Test func contentChangeInvalidatesTheParsedDocument() async throws {
        let url = try makePDF(pages: 2)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = PDFDocumentStore()
        let decoder = PDFPreviewRenderer(store: store)

        let before = try await decoder.render(url, itemIndex: 0, maxPixelSize: 400)
        #expect(before.itemCount == 2)

        try FileManager.default.removeItem(at: url)
        let replacement = try makePDF(pages: 1)
        try FileManager.default.moveItem(at: replacement, to: url)

        let after = try await decoder.render(url, itemIndex: 0, maxPixelSize: 400)
        #expect(after.itemCount == 1)
        #expect(store.documentLoads == 2)
    }

    @Test func reportsPasswordProtectedPDFHonestly() async throws {
        let plain = try makePDF(pages: 1)
        defer { try? FileManager.default.removeItem(at: plain) }
        let locked = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-locked-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: locked) }

        let document = try #require(PDFDocument(url: plain))
        #expect(document.write(to: locked, withOptions: [
            .userPasswordOption: "secret",
            .ownerPasswordOption: "secret",
        ]))

        await #expect(throws: PresentationPreparationError.passwordProtected) {
            _ = try await PDFPreviewRenderer().render(locked, itemIndex: 0, maxPixelSize: 400)
        }
    }

    private func makePDF(pages: Int) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-pdf-\(UUID().uuidString).pdf")
        let consumer = try #require(CGDataConsumer(url: url as CFURL))
        var mediaBox = CGRect(x: 0, y: 0, width: 400, height: 300)
        let context = try #require(CGContext(consumer: consumer, mediaBox: &mediaBox, nil))
        for page in 0 ..< pages {
            context.beginPDFPage(nil)
            context.setFillColor(CGColor(gray: 0.2 + 0.5 * CGFloat(page % 2), alpha: 1))
            context.fill(mediaBox)
            context.endPDFPage()
        }
        context.closePDF()
        return url
    }
}

private final class BlockingPDFDocumentLoader: @unchecked Sendable {
    private let lock = NSLock()
    private let firstLoadStarted = DispatchSemaphore(value: 0)
    private let duplicateLoadStarted = DispatchSemaphore(value: 0)
    private let loadRelease = DispatchSemaphore(value: 0)
    private let returnsDocument: Bool
    private var calls = 0

    init(returnsDocument: Bool = true) {
        self.returnsDocument = returnsDocument
    }

    var loadCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return calls
    }

    func load(_ url: URL) -> PDFDocument? {
        lock.lock()
        calls += 1
        let call = calls
        lock.unlock()

        if call == 1 {
            firstLoadStarted.signal()
        } else {
            duplicateLoadStarted.signal()
        }
        loadRelease.wait()
        return returnsDocument ? PDFDocument(url: url) : nil
    }

    func waitUntilFirstLoadStarts() -> Bool {
        firstLoadStarted.wait(timeout: .now() + 1) == .success
    }

    func waitForDuplicateLoad() -> Bool {
        duplicateLoadStarted.wait(timeout: .now() + 0.2) == .success
    }

    func releaseLoads() {
        loadRelease.signal()
        loadRelease.signal()
    }
}

private final class BlockingPDFRender: @unchecked Sendable {
    private let held = DispatchSemaphore(value: 0)
    private let releaseSignal = DispatchSemaphore(value: 0)

    func hold() {
        held.signal()
        releaseSignal.wait()
    }

    func waitUntilHeld() -> Bool {
        held.wait(timeout: .now() + 1) == .success
    }

    func release() {
        releaseSignal.signal()
    }
}

private final class PDFRenderStartProbe: @unchecked Sendable {
    private let started = DispatchSemaphore(value: 0)

    func recordStart() {
        started.signal()
    }

    func waitUntilStarted() -> Bool {
        started.wait(timeout: .now() + 1) == .success
    }
}

private final class PDFRenderCallProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0

    var callCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return calls
    }

    func recordCall() {
        lock.lock()
        calls += 1
        lock.unlock()
    }
}

private final class PDFTaskCompletionProbe: @unchecked Sendable {
    private let completed = DispatchSemaphore(value: 0)

    func recordCompletion() {
        completed.signal()
    }

    func waitUntilCompleted() -> Bool {
        completed.wait(timeout: .now() + 1) == .success
    }
}
