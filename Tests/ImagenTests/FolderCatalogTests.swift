import Foundation
@testable import Imagen
import Testing

struct FolderCatalogTests {
    @Test func acceptsSystemSpecialistAndTextFormats() {
        #expect(MediaFormatPolicy.accepts(URL(fileURLWithPath: "/tmp/photo.jpg")))
        #expect(MediaFormatPolicy.accepts(URL(fileURLWithPath: "/tmp/photo.heic")))
        #expect(MediaFormatPolicy.accepts(URL(fileURLWithPath: "/tmp/camera.cr3")))
        #expect(MediaFormatPolicy.accepts(URL(fileURLWithPath: "/tmp/art.psd")))
        #expect(MediaFormatPolicy.accepts(URL(fileURLWithPath: "/tmp/vector.svg")))
        #expect(MediaFormatPolicy.kind(for: URL(fileURLWithPath: "/tmp/vector.svg")) == .image)
        #expect(MediaFormatPolicy.accepts(URL(fileURLWithPath: "/tmp/document.pdf")))
        #expect(MediaFormatPolicy.kind(for: URL(fileURLWithPath: "/tmp/movie.mp4")) == .video)
        #expect(MediaFormatPolicy.accepts(URL(fileURLWithPath: "/tmp/notes.txt")))
        #expect(MediaFormatPolicy.kind(for: URL(fileURLWithPath: "/tmp/readme.md")) == .text(.markdown))
    }

    @Test func buildsNaturallySortedCatalog() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        for name in ["clip.mp4", "photo 10.png", "photo 2.png", "ignore.txt", ".hidden.jpg"] {
            FileManager.default.createFile(
                atPath: directory.appendingPathComponent(name).path,
                contents: Data()
            )
        }
        try FileManager.default.createDirectory(
            at: directory.appendingPathComponent("album.jpg", isDirectory: true),
            withIntermediateDirectories: false
        )
        FileManager.default.createFile(
            atPath: directory.appendingPathComponent("album.jpg/nested.png").path,
            contents: Data()
        )

        let selected = directory.appendingPathComponent("photo 2.png")
        let catalog = FolderCatalog(containing: selected)
        #expect(
            catalog.assets.map(\.name) == ["clip.mp4", "ignore.txt", "photo 2.png", "photo 10.png"]
        )
    }

    @Test func discoveryCancellationCancelsDetachedCatalogWorker() async throws {
        let builder = GatedCatalogBuilder()
        let discovery = FolderCatalogDiscovery(buildCatalog: builder.build)
        let selected = URL(fileURLWithPath: "/tmp/cancelled.png")

        let task = Task {
            try await discovery.discover(containing: selected)
        }
        try await waitUntil { await builder.hasStarted }

        task.cancel()
        try await waitUntil { await builder.wasCancelled }
        await builder.release()

        await #expect(throws: CancellationError.self) {
            try await task.value
        }
    }
}

private actor GatedCatalogBuilder {
    private var started = false
    private var cancelled = false
    private var released = false
    private var releaseContinuations: [CheckedContinuation<Void, Never>] = []

    var hasStarted: Bool {
        started
    }

    var wasCancelled: Bool {
        cancelled
    }

    func build(_ selectedURL: URL) async throws -> FolderCatalog {
        started = true
        await withTaskCancellationHandler {
            await waitUntilReleased()
        } onCancel: {
            Task { await self.recordCancellation() }
        }
        try Task.checkCancellation()
        return FolderCatalog(containing: selectedURL)
    }

    func release() {
        released = true
        releaseContinuations.forEach { $0.resume() }
        releaseContinuations.removeAll()
    }

    private func waitUntilReleased() async {
        guard !released else { return }
        await withCheckedContinuation { continuation in
            releaseContinuations.append(continuation)
        }
    }

    private func recordCancellation() {
        cancelled = true
    }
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
