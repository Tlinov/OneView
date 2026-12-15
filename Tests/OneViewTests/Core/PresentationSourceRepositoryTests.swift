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

        async let first = repository.prefetch(
            asset,
            plan: .text(.source(.plain))
        )
        async let second = repository.prefetch(
            asset,
            plan: .text(.source(.plain))
        )
        let outcomes = await (first, second)

        #expect(await loader.count == 1)
        #expect(outcomes.0 == .admitted)
        #expect(outcomes.1 == .admitted)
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

    @Test func pressureWhileResolvingCannotPublishLateSourceAndRetryCanAdmit() async throws {
        let url = try temporaryTextFile()
        defer { try? FileManager.default.removeItem(at: url) }
        let loader = PressureBoundTextSourceLoader()
        let budget = PresentationMemoryBudget(
            maximumRetainedBytes: 1024 * 1024,
            maximumTransientBytes: 1024 * 1024
        )
        let repository = PresentationSourceRepository(
            textDocumentLoader: loader.load,
            resourceBudget: budget
        )
        let asset = ImageAsset(url: url)
        let first = Task {
            await repository.prefetch(asset, plan: .text(.source(.plain)))
        }
        await loader.waitUntilFirstLoadStarted()

        await budget.handleMemoryPressure()
        await loader.releaseFirstLoad()

        #expect(await first.value == .cancelled)
        #expect(await budget.snapshot().neighborArtifacts == 0)
        #expect(await loader.count == 1)

        let retry = await repository.prefetch(asset, plan: .text(.source(.plain)))

        #expect(retry == .admitted)
        #expect(await loader.count == 2)
        #expect(await budget.snapshot().neighborArtifacts == 1)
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

    @Test func systemPreviewWarmSourceCarriesOneBoundedExactFrameAndIdentity() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-system-source-\(UUID().uuidString).unknown")
        try Data("fixture".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let budget = PresentationMemoryBudget(
            maximumRetainedBytes: 1024,
            maximumTransientBytes: 1024 * 1024
        )
        let warmFrame = try systemPreviewWarmFrame()
        let repository = PresentationSourceRepository(
            systemPreviewSourceLoader: { url, _ in
                PresentationSourceRepository.SystemPreviewSource(
                    sourceGeometry: warmFrame.sourceGeometry,
                    sourceFingerprint: FileContentFingerprint.make(for: url),
                    warmFrame: warmFrame
                )
            },
            resourceBudget: budget
        )

        await repository.prefetch(
            ImageAsset(url: url),
            plan: .systemPreview
        )
        #expect(await budget.snapshot().neighborArtifacts == 1)
        #expect(await budget.snapshot().retainedBytes >= warmFrame.image.bytesPerRow)
        let source = try await repository.takeSystemPreview(url)

        #expect(source.sourceGeometry == warmFrame.sourceGeometry)
        #expect(source.sourceFingerprint == FileContentFingerprint.make(for: url))
        #expect(source.warmFrame?.image === warmFrame.image)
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

    @Test func coldVisibleTakeDoesNotEvictWarmNeighborSourceFromTightBudget() async throws {
        let directory = try temporaryTextDirectory(fileCount: 2)
        defer { try? FileManager.default.removeItem(at: directory) }
        let neighborURL = directory.appendingPathComponent("0.txt")
        let coldVisibleURL = directory.appendingPathComponent("1.txt")
        let loader = CountingTextSourceLoader()
        // Budget holds only one 16-byte text artifact ("prepared" in UTF-16).
        let budget = PresentationMemoryBudget(
            maximumRetainedBytes: 16,
            maximumTransientBytes: 1024 * 1024
        )
        let repository = PresentationSourceRepository(
            textDocumentLoader: loader.load,
            resourceBudget: budget
        )

        #expect(await repository.prefetch(ImageAsset(url: neighborURL), plan: .text(.source(.plain))) == .admitted)
        #expect(await budget.snapshot().neighborArtifacts == 1)

        _ = try await repository.takeText(coldVisibleURL, format: .source(.plain))
        #expect(await budget.snapshot().neighborArtifacts == 1)
        #expect(await loader.count == 2)

        _ = try await repository.takeText(neighborURL, format: .source(.plain))
        #expect(await loader.count == 2)
        #expect(await budget.snapshot().neighborArtifacts == 0)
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

    private func systemPreviewWarmFrame() throws -> PassivePreviewArtifact {
        let context = try #require(CGContext(
            data: nil,
            width: 2,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 8,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let image = try #require(context.makeImage())
        return PassivePreviewArtifact(
            image: image,
            sourceGeometry: .inferredPoints(CGSize(width: 2, height: 1)),
            formatName: "TEST",
            itemIndex: 0,
            itemCount: 1
        )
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

private actor PressureBoundTextSourceLoader {
    private(set) var count = 0
    private var firstLoadStarted = false
    private var firstLoadStartedWaiters: [CheckedContinuation<Void, Never>] = []
    private var firstLoadRelease: CheckedContinuation<Void, Never>?

    func load(_ url: URL) async throws -> TextDocumentLoader.LoadedDocument {
        count += 1
        if count == 1 {
            firstLoadStarted = true
            firstLoadStartedWaiters.forEach { $0.resume() }
            firstLoadStartedWaiters.removeAll()
            await withCheckedContinuation { continuation in
                firstLoadRelease = continuation
            }
        }
        return loadedTextDocument(url)
    }

    func waitUntilFirstLoadStarted() async {
        guard !firstLoadStarted else { return }
        await withCheckedContinuation { continuation in
            firstLoadStartedWaiters.append(continuation)
        }
    }

    func releaseFirstLoad() {
        firstLoadRelease?.resume()
        firstLoadRelease = nil
    }
}

private func loadedTextDocument(_ url: URL) -> TextDocumentLoader.LoadedDocument {
    TextDocumentLoader.LoadedDocument(
        format: .source(.plain),
        source: "prepared",
        fileSnapshot: .init(
            encoding: .utf8(hasBOM: false),
            snapshot: StableFileContentSnapshot(
                url: url, data: Data("prepared".utf8),
                fingerprint: FileContentFingerprint.make(for: url)
            )
        )
    )
}
