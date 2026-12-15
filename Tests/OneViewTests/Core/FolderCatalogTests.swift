import Foundation
@testable import OneView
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
        #expect(MediaFormatPolicy.category(for: URL(fileURLWithPath: "/tmp/photo.png")) == .images)
        #expect(MediaFormatPolicy.category(for: URL(fileURLWithPath: "/tmp/document.pdf")) == .pdf)
        #expect(MediaFormatPolicy.category(for: URL(fileURLWithPath: "/tmp/movie.mp4")) == .video)
        #expect(MediaFormatPolicy.category(for: URL(fileURLWithPath: "/tmp/source.swift")) == .text)
    }

    @Test func automaticModeKeepsTheSelectedCategoryAndOnlyAssignedExtensions() async throws {
        let fixture = try FolderCatalogFixture(names: [
            "01.png", "02.jpg", "03.pdf", "04.mp4", "05.txt", "06.md",
        ])
        defer { fixture.remove() }
        let resolver = RecordingAssignmentResolver(assignedExtensions: ["txt"])
        let discovery = FolderCatalogDiscovery(resolveAssignments: { urls in
            await resolver.resolve(urls)
        })

        let catalog = try await discovery.discover(
            containing: fixture.url("01.png"),
            behavior: .defaults
        )

        #expect(catalog.assets.map(\.name) == ["01.png", "02.jpg", "05.txt"])
        let calls = await resolver.calls
        #expect(calls.count == 1)
        #expect(Set(calls[0].map(\.pathExtension)) == ["pdf", "mp4", "txt", "md"])
    }

    @Test func automaticModeChecksEachUniqueExtensionOnce() async throws {
        let fixture = try FolderCatalogFixture(names: [
            "selected.png", "one.txt", "two.txt", "three.md", "four.md",
        ])
        defer { fixture.remove() }
        let resolver = RecordingAssignmentResolver(assignedExtensions: [])
        let discovery = FolderCatalogDiscovery(resolveAssignments: { urls in
            await resolver.resolve(urls)
        })

        _ = try await discovery.discover(
            containing: fixture.url("selected.png"),
            behavior: .defaults
        )

        let calls = await resolver.calls
        #expect(calls.count == 1)
        #expect(calls[0].map(\.pathExtension).sorted() == ["md", "txt"])
    }

    @Test func automaticProbeFailureConservativelyKeepsTheSelectedCategory() async throws {
        let fixture = try FolderCatalogFixture(names: ["01.png", "02.jpg", "03.txt"])
        defer { fixture.remove() }
        let discovery = FolderCatalogDiscovery(resolveAssignments: { _ in [] })

        let catalog = try await discovery.discover(
            containing: fixture.url("01.png"),
            behavior: .defaults
        )

        #expect(catalog.assets.map(\.name) == ["01.png", "02.jpg"])
    }

    @Test func sameCategoryAndAllSupportedModesHaveDistinctCatalogs() async throws {
        let fixture = try FolderCatalogFixture(names: [
            "01.txt", "02.md", "03.swift", "04.png", "05.pdf", "06.mov",
        ])
        defer { fixture.remove() }
        let discovery = FolderCatalogDiscovery()
        let sameCategory = try await discovery.discover(
            containing: fixture.url("01.txt"),
            behavior: behaviorSnapshot(folderNavigationMode: .sameCategory)
        )
        let allSupported = try await discovery.discover(
            containing: fixture.url("01.txt"),
            behavior: behaviorSnapshot(folderNavigationMode: .allSupported)
        )

        #expect(sameCategory.assets.map(\.name) == ["01.txt", "02.md", "03.swift"])
        #expect(allSupported.assets.map(\.name) == [
            "01.txt", "02.md", "03.swift", "04.png", "05.pdf", "06.mov",
        ])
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
        let catalog = try FolderCatalog(
            selectedURL: selected,
            candidates: #require(FolderCatalog.candidates(containing: selected)),
            mode: .allSupported,
            assignedExtensions: []
        )
        #expect(
            catalog.assets.map(\.name) == ["clip.mp4", "ignore.txt", "photo 2.png", "photo 10.png"]
        )
    }

    @Test func enumerationStopsOnCancellation() throws {
        let fixture = try FolderCatalogFixture(names: ["1.png", "2.png", "3.png"])
        defer { fixture.remove() }
        var checks = 0
        let result = FolderCatalog.candidates(containing: fixture.url("1.png")) {
            checks += 1
            return checks == 2
        }
        #expect(result == nil)
        #expect(checks == 2)
    }

    @Test func keepsExplicitHiddenSelectionAndSymlinksButSkipsDirectoriesAndOtherHiddenFiles() async throws {
        let fixture = try FolderCatalogFixture(names: [".open.png", ".other.png", "01 #%.png"])
        defer { fixture.remove() }
        try FileManager.default.createDirectory(at: fixture.url("folder.png"), withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(
            at: fixture.url("link.png"), withDestinationURL: fixture.url("01 #%.png")
        )
        let selected = fixture.url(".open.png")
        let catalog = try await FolderCatalogDiscovery().discover(containing: selected, behavior: .defaults)
        #expect(Set(catalog.assets.map(\.url)) == [selected, fixture.url("01 #%.png"), fixture.url("link.png")])
        #expect(catalog.assets.count == 3)
    }

    @Test func linkedFolderPreservesSelectionAndEscapedFileNamesExactlyOnce() async throws {
        let fixture = try FolderCatalogFixture(names: [])
        defer { fixture.remove() }
        let folder = fixture.url("Оригинал")
        let alias = fixture.url("Папка #1")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: folder)
        let names = ["файл #1.png", "файл %20.png", "трек 空.png"]
        for name in names {
            try Data().write(to: folder.appending(path: name))
        }
        let selected = alias.appending(path: names[0])
        let catalog = try await FolderCatalogDiscovery().discover(containing: selected, behavior: .defaults)
        #expect(catalog.assets.count == names.count)
        #expect(Set(catalog.assets.map(\.url)) == Set(names.map { alias.appending(path: $0).standardizedFileURL }))
        #expect(catalog.assets.count(where: { $0.url == selected.standardizedFileURL }) == 1)
    }

    @Test func discoveryCancellationPropagatesThroughAssignmentResolution() async throws {
        let fixture = try FolderCatalogFixture(names: ["selected.png", "other.txt"])
        defer { fixture.remove() }
        let resolver = GatedAssignmentResolver()
        let discovery = FolderCatalogDiscovery(resolveAssignments: resolver.resolve)
        let selected = fixture.url("selected.png")

        let task = Task {
            try await discovery.discover(
                containing: selected,
                behavior: ViewerBehaviorSnapshot.defaults
            )
        }
        try await waitUntil { await resolver.hasStarted }

        task.cancel()
        try await waitUntil { await resolver.wasCancelled }
        await resolver.release()

        await #expect(throws: CancellationError.self) {
            try await task.value
        }
    }
}

private func behaviorSnapshot(
    folderNavigationMode: FolderNavigationMode
) -> ViewerBehaviorSnapshot {
    let defaults = ViewerBehaviorSnapshot.defaults
    return ViewerBehaviorSnapshot(
        folderNavigationMode: folderNavigationMode,
        windowBrowsingBehavior: defaults.windowBrowsingBehavior,
        zoomBehavior: defaults.zoomBehavior,
        autoplayAnimations: defaults.autoplayAnimations,
        autoplayVideos: defaults.autoplayVideos,
        svgScriptPolicy: defaults.svgScriptPolicy,
        singleClickTogglesChrome: defaults.singleClickTogglesChrome,
        horizontalSwipeNavigation: defaults.horizontalSwipeNavigation,
        verticalPageSwipeNavigation: defaults.verticalPageSwipeNavigation
    )
}

private struct FolderCatalogFixture {
    let directory: URL

    init(names: [String]) throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-folder-catalog-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for name in names {
            let created = FileManager.default.createFile(
                atPath: directory.appendingPathComponent(name).path,
                contents: Data()
            )
            guard created else {
                throw CocoaError(.fileWriteUnknown)
            }
        }
    }

    func url(_ name: String) -> URL {
        directory.appendingPathComponent(name)
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }
}

private actor RecordingAssignmentResolver {
    private(set) var calls: [[URL]] = []
    let assignedExtensions: Set<String>

    init(assignedExtensions: Set<String>) {
        self.assignedExtensions = assignedExtensions
    }

    func resolve(_ urls: [URL]) -> Set<String> {
        calls.append(urls)
        return assignedExtensions
    }
}

private actor GatedAssignmentResolver {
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

    func resolve(_: [URL]) async -> Set<String> {
        started = true
        await withTaskCancellationHandler {
            await waitUntilReleased()
        } onCancel: {
            Task { await self.recordCancellation() }
        }
        return ["txt"]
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
