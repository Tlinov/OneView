import CoreGraphics
import Foundation
@testable import OneView
import Testing

struct PresentationSourceRepositoryTests {
    @Test func prefetchedTextSourceIsConsumedByTheVisibleLoadWithoutReadingAgain() async throws {
        let url = try temporaryTextFile()
        defer { try? FileManager.default.removeItem(at: url) }
        let loader = CountingTextSourceLoader()
        let budget = PresentationMemoryBudget(maximumRetainedBytes: 1024 * 1024, maximumTransientBytes: 1024 * 1024)
        let repository = PresentationSourceRepository(
            textDocumentLoader: loader.load,
            resourceBudget: budget
        )
        let asset = ImageAsset(url: url)

        await repository.prefetch(
            asset,
            plan: .text(.source(.plain))
        )
        #expect(await loader.count == 1)
        #expect(await budget.snapshot().neighborArtifacts == 1)

        let loaded = try await repository.takeText(url, format: .source(.plain))

        #expect(loaded.source == "prepared")
        #expect(await loader.count == 1)
        #expect(await budget.snapshot().neighborArtifacts == 0)
    }

    @Test func concurrentNeighborRequestsShareOneSourcePreparation() async throws {
        let url = try temporaryTextFile()
        defer { try? FileManager.default.removeItem(at: url) }
        let loader = CountingTextSourceLoader(delay: .milliseconds(50))
        let repository = PresentationSourceRepository { url in
            try await loader.load(url)
        }
        let asset = ImageAsset(url: url)

        async let first: Void = repository.prefetch(
            asset,
            plan: .text(.source(.plain))
        )
        async let second: Void = repository.prefetch(
            asset,
            plan: .text(.source(.plain))
        )
        _ = await (first, second)

        #expect(await loader.count == 1)
    }

    @Test func memoryPressureMakesTheNextVisibleLoadPrepareTheSourceAgain() async throws {
        let url = try temporaryTextFile()
        defer { try? FileManager.default.removeItem(at: url) }
        let loader = CountingTextSourceLoader()
        let budget = PresentationMemoryBudget(maximumRetainedBytes: 1024 * 1024, maximumTransientBytes: 1024 * 1024)
        let repository = PresentationSourceRepository(
            textDocumentLoader: loader.load,
            resourceBudget: budget
        )
        let asset = ImageAsset(url: url)

        await repository.prefetch(
            asset,
            plan: .text(.source(.plain))
        )
        await budget.handleMemoryPressure()
        _ = try await repository.takeText(url, format: .source(.plain))

        #expect(await loader.count == 2)
    }

    @Test func byteBudgetRetainsMoreThanTheFormerSourceCountLimit() async throws {
        let directory = try temporaryTextDirectory(fileCount: 12)
        defer { try? FileManager.default.removeItem(at: directory) }
        let loader = CountingTextSourceLoader()
        let budget = PresentationMemoryBudget(
            maximumRetainedBytes: 1024 * 1024,
            maximumTransientBytes: 1024 * 1024
        )
        let repository = PresentationSourceRepository(
            textDocumentLoader: loader.load,
            resourceBudget: budget
        )

        for index in 0 ..< 12 {
            await repository.prefetch(
                ImageAsset(url: directory.appendingPathComponent("\(index).txt")),
                plan: .text(.source(.plain))
            )
        }

        #expect(await budget.snapshot().neighborArtifacts == 12)
        #expect(await loader.count == 12)
    }

    @Test func completedSourceIsCachedUnderItsExactLoadedIdentity() async throws {
        let url = try temporaryTextFile()
        defer { try? FileManager.default.removeItem(at: url) }
        let loader = RekeyingTextSourceLoader()
        let repository = PresentationSourceRepository { url in
            try await loader.load(url)
        }

        await repository.prefetch(
            ImageAsset(url: url),
            plan: .text(.source(.plain))
        )
        let loaded = try await repository.takeText(url, format: .source(.plain))

        #expect(loaded.source == "prepared")
        #expect(await loader.count == 1)
    }

    @Test func cancelledWaiterLeavesBeforeTheSharedSourcePreparationCompletes() async throws {
        let url = try temporaryTextFile()
        defer { try? FileManager.default.removeItem(at: url) }
        let loader = BlockingTextSourceLoader()
        let repository = PresentationSourceRepository(textDocumentLoader: loader.load)
        let request = Task {
            try await repository.takeText(url, format: .source(.plain))
        }
        await loader.waitUntilStarted()

        request.cancel()
        await #expect(throws: CancellationError.self) {
            try await request.value
        }
        #expect(await !loader.wasReleased)

        await loader.release()
    }

    @Test func visibleLoadMovesAheadOfQueuedNeighborPreparation() async throws {
        let directory = try temporaryTextDirectory(fileCount: 3)
        defer { try? FileManager.default.removeItem(at: directory) }
        let blocker = directory.appendingPathComponent("0.txt")
        let neighbor = directory.appendingPathComponent("1.txt")
        let visible = directory.appendingPathComponent("2.txt")
        let loader = OrderedTextSourceLoader(blockedURL: blocker)
        let repository = PresentationSourceRepository(
            textDocumentLoader: loader.load,
            maximumConcurrentPreparations: 1
        )
        let blockerPrefetch = Task {
            await repository.prefetch(
                ImageAsset(url: blocker),
                plan: .text(.source(.plain))
            )
        }
        await loader.waitForStarts(1)
        let neighborPrefetch = Task {
            await repository.prefetch(
                ImageAsset(url: neighbor),
                plan: .text(.source(.plain))
            )
        }
        let visibleLoad = Task {
            try await repository.takeText(visible, format: .source(.plain))
        }
        try await waitUntil {
            await repository.preparationSnapshot() == .init(running: 1, queued: 2)
        }

        await loader.releaseBlockedLoad()
        _ = try await visibleLoad.value
        #expect(await loader.startedNames.prefix(2) == ["0.txt", "2.txt"])

        await blockerPrefetch.value
        await neighborPrefetch.value
    }

    @Test func cancelledQueuedNeighborNeverConsumesAPreparationSlot() async throws {
        let directory = try temporaryTextDirectory(fileCount: 2)
        defer { try? FileManager.default.removeItem(at: directory) }
        let blocker = directory.appendingPathComponent("0.txt")
        let obsolete = directory.appendingPathComponent("1.txt")
        let loader = OrderedTextSourceLoader(blockedURL: blocker)
        let repository = PresentationSourceRepository(
            textDocumentLoader: loader.load,
            maximumConcurrentPreparations: 1
        )
        let blockerPrefetch = Task {
            await repository.prefetch(
                ImageAsset(url: blocker),
                plan: .text(.source(.plain))
            )
        }
        await loader.waitForStarts(1)
        let obsoletePrefetch = Task {
            await repository.prefetch(
                ImageAsset(url: obsolete),
                plan: .text(.source(.plain))
            )
        }
        try await waitUntil {
            await repository.preparationSnapshot() == .init(running: 1, queued: 1)
        }

        obsoletePrefetch.cancel()
        await obsoletePrefetch.value
        try await waitUntil {
            await repository.preparationSnapshot() == .init(running: 1, queued: 0)
        }
        await loader.releaseBlockedLoad()
        await blockerPrefetch.value
        try await Task.sleep(for: .milliseconds(20))

        #expect(await loader.startedNames == ["0.txt"])
    }

    @Test func systemPreviewWarmSourceProvidesGeometryWithoutCreatingASurface() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-system-source-\(UUID().uuidString).unknown")
        try Data("fixture".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let generator = QuickLookSourceGenerator()
        let budget = PresentationMemoryBudget(
            maximumRetainedBytes: 1024,
            maximumTransientBytes: 1024 * 1024
        )
        let repository = PresentationSourceRepository(
            systemPreviewRenderer: QuickLookPreviewRenderer { url, size in
                try await generator.generate(url, size)
            },
            resourceBudget: budget
        )

        await repository.prefetch(
            ImageAsset(url: url),
            plan: .systemPreview
        )
        #expect(await budget.snapshot().neighborArtifacts == 1)
        #expect(await budget.snapshot().retainedBytes < 1024)
        let source = try await repository.takeSystemPreview(url)

        #expect(source.sourceGeometry == .inferredPoints(CGSize(width: 320, height: 180)))
        #expect(await generator.count == 1)
        #expect(await budget.snapshot().retainedBytes == 0)
    }

    @Test func pdfNeighborRetainsOnlyMetadataAndVisibleLoadOwnsFreshPDFKitDocument() async throws {
        let url = try temporaryPDFFile()
        defer { try? FileManager.default.removeItem(at: url) }
        let budget = PresentationMemoryBudget(
            maximumRetainedBytes: 1024,
            maximumTransientBytes: 32 * 1024 * 1024
        )
        let repository = PresentationSourceRepository(resourceBudget: budget)

        await repository.prefetch(ImageAsset(url: url), plan: .pdf)

        let warmed = await budget.snapshot()
        #expect(warmed.neighborArtifacts == 1)
        #expect(warmed.retainedBytes < 1024)

        let source = try await repository.takePDF(url)

        #expect(source.pageCount == 2)
        #expect(source.sourceFingerprint == FileContentFingerprint.make(for: url))
        #expect(await budget.snapshot().neighborArtifacts == 0)
        #expect(await budget.snapshot().reservedBytes == 0)
    }

    @Test func videoNeighborRetainsOnlyMetadataAndVisibleLoadOwnsFreshAVAsset() async throws {
        let url = try #require(Bundle.module.url(
            forResource: "video-playback",
            withExtension: "mov",
            subdirectory: "Fixtures"
        ))
        let budget = PresentationMemoryBudget(
            maximumRetainedBytes: 1024,
            maximumTransientBytes: 64 * 1024 * 1024
        )
        let repository = PresentationSourceRepository(resourceBudget: budget)

        await repository.prefetch(ImageAsset(url: url), plan: .video)

        let warmed = await budget.snapshot()
        #expect(warmed.neighborArtifacts == 1)
        #expect(warmed.retainedBytes < 1024)

        let source = try await repository.takeVideo(url)

        #expect(source.pixelSize.width > 0)
        #expect(source.duration > 0)
        #expect(source.sourceFingerprint == FileContentFingerprint.make(for: url))
        #expect(await budget.snapshot().neighborArtifacts == 0)
        #expect(await budget.snapshot().reservedBytes == 0)
    }

    private func temporaryTextFile() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-source-repository-\(UUID().uuidString).txt")
        try Data("source".utf8).write(to: url)
        return url
    }

    private func temporaryPDFFile() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-warm-pdf-\(UUID().uuidString).pdf")
        let consumer = try #require(CGDataConsumer(url: url as CFURL))
        var mediaBox = CGRect(x: 0, y: 0, width: 400, height: 300)
        let context = try #require(CGContext(consumer: consumer, mediaBox: &mediaBox, nil))
        for _ in 0 ..< 2 {
            context.beginPDFPage(nil)
            context.endPDFPage()
        }
        context.closePDF()
        return url
    }

    private func temporaryTextDirectory(fileCount: Int) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-source-queue-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for index in 0 ..< fileCount {
            try Data("source \(index)".utf8).write(
                to: directory.appendingPathComponent("\(index).txt")
            )
        }
        return directory
    }

    private func waitUntil(
        timeout: Duration = .seconds(1),
        _ condition: @escaping @Sendable () async -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while await !condition(), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(await condition())
    }
}

private actor CountingTextSourceLoader {
    private(set) var count = 0
    private let delay: Duration

    init(delay: Duration = .zero) {
        self.delay = delay
    }

    func load(_ url: URL) async throws -> TextDocumentLoader.LoadedDocument {
        count += 1
        if delay > .zero {
            try await Task.sleep(for: delay)
        }
        return loadedTextDocument(url)
    }
}

private actor RekeyingTextSourceLoader {
    private(set) var count = 0

    func load(_ url: URL) throws -> TextDocumentLoader.LoadedDocument {
        count += 1
        if count == 1 {
            try Data("change".utf8).write(to: url)
        }
        return loadedTextDocument(url)
    }
}

private actor BlockingTextSourceLoader {
    private var started = false
    private var startedWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseContinuation: CheckedContinuation<Void, Never>?
    private(set) var wasReleased = false

    func load(_ url: URL) async throws -> TextDocumentLoader.LoadedDocument {
        started = true
        startedWaiters.forEach { $0.resume() }
        startedWaiters.removeAll()
        await withCheckedContinuation { continuation in
            releaseContinuation = continuation
        }
        return loadedTextDocument(url)
    }

    func waitUntilStarted() async {
        if started { return }
        await withCheckedContinuation { continuation in
            startedWaiters.append(continuation)
        }
    }

    func release() {
        wasReleased = true
        releaseContinuation?.resume()
        releaseContinuation = nil
    }
}

private actor QuickLookSourceGenerator {
    private(set) var count = 0

    func generate(_: URL, _: CGSize) throws -> CGImage {
        count += 1
        let context = CGContext(
            data: nil,
            width: 320,
            height: 180,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
        return try #require(context?.makeImage())
    }
}

private actor OrderedTextSourceLoader {
    private(set) var startedNames: [String] = []
    private let blockedURL: URL
    private var startWaiters: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []
    private var blockedContinuation: CheckedContinuation<Void, Never>?

    init(blockedURL: URL) {
        self.blockedURL = blockedURL.standardizedFileURL
    }

    func load(_ url: URL) async throws -> TextDocumentLoader.LoadedDocument {
        startedNames.append(url.lastPathComponent)
        resumeSatisfiedStartWaiters()
        if url.standardizedFileURL == blockedURL {
            await withCheckedContinuation { continuation in
                blockedContinuation = continuation
            }
        }
        return loadedTextDocument(url)
    }

    func waitForStarts(_ count: Int) async {
        if startedNames.count >= count { return }
        await withCheckedContinuation { continuation in
            startWaiters.append((count, continuation))
        }
    }

    func releaseBlockedLoad() {
        blockedContinuation?.resume()
        blockedContinuation = nil
    }

    private func resumeSatisfiedStartWaiters() {
        var remaining: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []
        for waiter in startWaiters {
            if startedNames.count >= waiter.count {
                waiter.continuation.resume()
            } else {
                remaining.append(waiter)
            }
        }
        startWaiters = remaining
    }
}

private func loadedTextDocument(_ url: URL) -> TextDocumentLoader.LoadedDocument {
    TextDocumentLoader.LoadedDocument(
        format: .source(.plain),
        source: "prepared",
        fileSnapshot: .init(
            encoding: .utf8(hasBOM: false),
            fingerprint: FileContentFingerprint.make(for: url)
        )
    )
}
