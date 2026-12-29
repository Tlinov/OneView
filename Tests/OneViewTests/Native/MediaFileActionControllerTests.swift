import AppKit
@testable import OneView
@testable import OneViewApplication
import Testing

@MainActor
struct MediaFileActionControllerTests {
    @Test func destinationKeepsTheFileInItsFolderAndRejectsPathTraversal() {
        let asset = ImageAsset(url: URL(fileURLWithPath: "/tmp/media/original.png"))

        #expect(
            MediaFileActionController.destinationURL(for: asset, fileName: "renamed.webp")
                == URL(fileURLWithPath: "/tmp/media/renamed.webp")
        )
        #expect(MediaFileActionController.destinationURL(for: asset, fileName: "../escape.png") == nil)
        #expect(MediaFileActionController.destinationURL(for: asset, fileName: "   ") == nil)
    }

    @Test func copyAndCutPublishAStandardFileURL() {
        let pasteboard = RecordingMediaFilePasteboard()
        let controller = MediaFileActionController(
            workspace: RecordingMediaFileWorkspace(),
            pasteboard: pasteboard
        )
        let asset = ImageAsset(url: URL(fileURLWithPath: "/tmp/photo.png"))

        controller.copy(asset)
        #expect(pasteboard.urls == [asset.url])
        #expect(pasteboard.strings[MediaFileActionController.cutPasteboardType] == nil)

        controller.cut(asset)
        #expect(pasteboard.urls == [asset.url])
        #expect(pasteboard.strings[MediaFileActionController.cutPasteboardType] == "cut")
        #expect(
            pasteboard.dataByType[MediaFileActionController.preferredDropEffectType]
                == Data([2, 0, 0, 0])
        )
    }

    @Test func openWithChoicesExcludeOneViewAndDeduplicateApplications() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let oneview = try application(in: directory, name: "OneView", bundleID: "com.oneview.viewer")
        let preview = try application(in: directory, name: "Preview", bundleID: "com.apple.Preview")
        let workspace = RecordingMediaFileWorkspace(applications: [preview, oneview, preview])
        let controller = MediaFileActionController(workspace: workspace)

        #expect(controller.openOptions(
            for: ImageAsset(url: directory.appendingPathComponent("a.png"))
        ).applications == [
            MediaFileApplication(url: preview, name: "Preview"),
        ])
    }

    @Test func renameReopensTheMovedFileAtItsNewIdentity() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let sourceURL = directory.appendingPathComponent("original.txt")
        let destinationURL = directory.appendingPathComponent("renamed.txt")
        try Data("content".utf8).write(to: sourceURL)
        let viewer = textViewer()
        viewer.open(sourceURL)
        await viewer.loadingTask?.value
        try #require(viewer.visibleAssetID == sourceURL)
        let asset = try #require(viewer.visibleFileContext?.asset)
        let fileManager = RecordingMediaFileManager()
        var mutations: [FileMutation] = []
        let controller = MediaFileActionController(
            workspace: RecordingMediaFileWorkspace(),
            fileManager: fileManager,
            fileMutationSink: { mutations.append($0) }
        )

        controller.rename(asset, to: destinationURL.lastPathComponent, viewer: viewer)
        try await waitUntil { viewer.visibleAssetID == destinationURL }

        #expect(fileManager.move == FileMove(source: sourceURL, destination: destinationURL))
        guard case let .moved(target, movedURL) = try #require(mutations.first) else {
            Issue.record("Expected one moved outcome")
            return
        }
        #expect(target.asset.presentationSessionID == asset.presentationSessionID)
        #expect(movedURL == destinationURL)
    }

    @Test func trashRemovalLeavesNoDeadSelectedAsset() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let sourceURL = directory.appendingPathComponent("deleted.txt")
        try Data("content".utf8).write(to: sourceURL)
        let viewer = textViewer()
        viewer.open(sourceURL)
        await viewer.loadingTask?.value
        try #require(viewer.visibleAssetID == sourceURL)
        let asset = try #require(viewer.visibleFileContext?.asset)
        let fileManager = RecordingMediaFileManager()
        let controller = MediaFileActionController(
            workspace: RecordingMediaFileWorkspace(),
            fileManager: fileManager
        )

        controller.moveToTrash(asset, viewer: viewer)
        try await waitUntil { viewer.isEmpty }

        #expect(fileManager.trashedURL == sourceURL)
        #expect(viewer.catalog.isEmpty)
        #expect(viewer.selectedIndex == nil)
    }

    @Test func filesystemFailureLeavesEveryViewerOwnerAndMutationSinkUntouched() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let sourceURL = directory.appendingPathComponent("source.txt")
        let destinationURL = directory.appendingPathComponent("destination.txt")
        try Data("content".utf8).write(to: sourceURL)
        let viewer = textViewer()
        viewer.open(sourceURL)
        await viewer.loadingTask?.value
        try #require(viewer.visibleAssetID == sourceURL)
        let asset = try #require(viewer.visibleFileContext?.asset)
        let initialSessionID = asset.presentationSessionID
        let fileManager = RecordingMediaFileManager(failure: .denied)
        var mutations: [FileMutation] = []
        var presentedErrors: [(String, String)] = []
        let controller = MediaFileActionController(
            workspace: RecordingMediaFileWorkspace(),
            fileManager: fileManager,
            fileMutationSink: { mutations.append($0) },
            errorPresenter: { presentedErrors.append(($0, $1)) }
        )

        controller.rename(asset, to: destinationURL.lastPathComponent, viewer: viewer)
        try await waitUntil { !presentedErrors.isEmpty }

        #expect(fileManager.move == FileMove(source: sourceURL, destination: destinationURL))
        #expect(mutations.isEmpty)
        #expect(viewer.catalog.map(\.url) == [sourceURL])
        #expect(viewer.visibleFileContext?.asset.url == sourceURL)
        #expect(viewer.visibleFileContext?.asset.presentationSessionID == initialSessionID)
        #expect(viewer.replacementFailure == nil)
    }

    private func application(in directory: URL, name: String, bundleID: String) throws -> URL {
        let application = directory.appendingPathComponent("\(name).app", isDirectory: true)
        let contents = application.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "CFBundleIdentifier": bundleID,
            "CFBundleName": name,
        ]
        let data = try PropertyListSerialization.data(
            fromPropertyList: plist,
            format: .xml,
            options: 0
        )
        try data.write(to: contents.appendingPathComponent("Info.plist"))
        return application
    }

    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-file-actions-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func textViewer() -> ViewerModel {
        ViewerModel(
            sourceRepository: PresentationSourceRepository { url in
                TextDocumentLoader.LoadedDocument(
                    format: .source(.plain),
                    source: "content",
                    fileSnapshot: TextDocumentLoader.FileSnapshot(
                        encoding: .utf8(hasBOM: false),
                        snapshot: StableFileContentSnapshot(
                            url: url, data: Data("content".utf8),
                            fingerprint: FileContentFingerprint.make(for: url)
                        )
                    )
                )
            }
        )
    }

    private func waitUntil(
        timeout: Duration = .seconds(1),
        _ condition: @escaping @MainActor () -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while !condition(), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(condition())
    }
}

private extension ViewerModel {
    var visibleAssetID: URL? {
        switch state {
        case let .presented(asset, _), let .failed(asset, _):
            asset.id
        case .empty:
            nil
        }
    }

    var isEmpty: Bool {
        if case .empty = state { true } else { false }
    }
}

private struct FileMove: Equatable {
    let source: URL
    let destination: URL
}

private final class RecordingMediaFileManager: MediaFileManaging {
    enum Failure: Error {
        case denied
    }

    var move: FileMove?
    var trashedURL: URL?
    let failure: Failure?

    init(failure: Failure? = nil) {
        self.failure = failure
    }

    func fileExists(atPath _: String) -> Bool {
        false
    }

    func moveItem(at sourceURL: URL, to destinationURL: URL) throws {
        move = FileMove(source: sourceURL, destination: destinationURL)
        if let failure { throw failure }
    }

    func trashItem(
        at url: URL,
        resultingItemURL _: AutoreleasingUnsafeMutablePointer<NSURL?>?
    ) throws {
        trashedURL = url
        if let failure { throw failure }
    }
}

private final class RecordingMediaFilePasteboard: OneViewPasteboardWriting {
    private var objects: [NSPasteboardWriting] = []
    private(set) var strings: [NSPasteboard.PasteboardType: String] = [:]
    private(set) var dataByType: [NSPasteboard.PasteboardType: Data] = [:]

    var urls: [URL] {
        objects.compactMap { ($0 as? NSURL).map { $0 as URL } }
    }

    func clearContents() -> Int {
        objects.removeAll()
        strings.removeAll()
        dataByType.removeAll()
        return 1
    }

    func writeObjects(_ objects: [NSPasteboardWriting]) -> Bool {
        self.objects = objects
        return true
    }

    func setData(_ data: Data?, forType dataType: NSPasteboard.PasteboardType) -> Bool {
        dataByType[dataType] = data
        return true
    }

    func setString(_ string: String, forType dataType: NSPasteboard.PasteboardType) -> Bool {
        strings[dataType] = string
        return true
    }
}

@MainActor
private final class RecordingMediaFileWorkspace: ExternalReferenceWorkspace {
    let applications: [URL]

    init(applications: [URL] = []) {
        self.applications = applications
    }

    func defaultApplicationURL(for _: URL) -> URL? {
        applications.first
    }

    func applicationURLs(for _: URL) -> [URL] {
        applications
    }

    func openReference(_: URL) {}
    func openReference(_: URL, withApplicationAt _: URL) {}
    func revealReference(_: URL) {}
}

extension MediaFileActionControllerTests {
    @Test(arguments: [true, false])
    func atomicReplacementBeforeTheCommandCannotRenameOrTrashAnotherFile(trash: Bool) async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("image.png")
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 16, bitsPerPixel: 32
        ))
        try #require(bitmap.representation(using: .png, properties: [:])).write(to: source)
        let viewer = ViewerModel()
        viewer.open([source, directory.appendingPathComponent("other.png")])
        try await waitUntil(timeout: .seconds(3)) { viewer.committedAssetURL == source }
        let asset = try #require(viewer.visibleFileContext?.asset)
        let previous = FileContentFingerprint.make(for: source)
        try Data("replacement".utf8).write(to: source, options: .atomic)
        try #require(previous != FileContentFingerprint.make(for: source))
        try await assertRefused(asset, viewer: viewer, trash: trash)
    }

    @Test(arguments: [true, false])
    func replacementDuringAFileActionsPendingSaveIsRejectedAfterTheWait(trash: Bool) async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("document.txt")
        try Data("original".utf8).write(to: source)
        let gate = FileActionSaveGate()
        defer { gate.release() }
        let original = try await TextDocumentLoader.loadDocument(source)
        let document = EditableTextDocument(
            url: source, format: original.format, source: original.source,
            fileSnapshot: original.fileSnapshot, writer: { _, _ in await gate.wait() }
        )
        let text = TextPresentationController(firstFrameProof: { _ in })
        defer { text.invalidate() }
        let viewer = ViewerModel(candidateFactory: PresentationCandidateFactory(buildOverride: { asset, _ in
            PresentationCandidate(asset: asset, presentation: .text(text), preparation: {
                try await text.prepareReplacement(document)
                try await text.commitPreparedReplacement(document)
            })
        }))
        viewer.open([source, directory.appendingPathComponent("other.txt")])
        try await waitUntil(timeout: .seconds(4)) { viewer.committedAssetURL == source }
        let asset = try #require(viewer.visibleFileContext?.asset)
        text.beginEditTransition()
        document.replaceSource("own pending edit", composing: true)
        try await assertRefused(asset, viewer: viewer, trash: trash) {
            try await waitUntil { gate.isWaiting }
            try #require(gate.isWaiting)
            try Data("replacement".utf8).write(to: source, options: .atomic)
            gate.release()
        }
        #expect(document.saveState == .saved)
    }

    private func assertRefused(
        _ asset: ImageAsset,
        viewer: ViewerModel,
        trash: Bool,
        whilePending: () async throws -> Void = {}
    ) async throws {
        let manager = RecordingMediaFileManager()
        var mutations: [FileMutation] = []
        var errors: [String] = []
        let actions = MediaFileActionController(
            workspace: RecordingMediaFileWorkspace(), fileManager: manager, pasteboard: RecordingMediaFilePasteboard(),
            fileMutationSink: { mutations.append($0) }, errorPresenter: { _, message in errors.append(message) }
        )
        if trash {
            actions.moveToTrash(asset, viewer: viewer)
        } else {
            actions.rename(asset, to: "changed.txt", viewer: viewer)
        }
        try await whilePending()
        try await waitUntil { !errors.isEmpty || !mutations.isEmpty }
        #expect(errors == [FileActionError.changed.localizedDescription])
        #expect(manager.move == nil)
        #expect(manager.trashedURL == nil)
        #expect(mutations.isEmpty)
        #expect(viewer.visibleFileContext?.asset.presentationSessionID == asset.presentationSessionID)
        #expect(try Data(contentsOf: asset.url) == Data("replacement".utf8))
        withExtendedLifetime(actions) {}
    }
}

@MainActor
private final class FileActionSaveGate {
    private var waiter: CheckedContinuation<Void, Never>?
    private var released = false
    var isWaiting: Bool {
        waiter != nil
    }

    func wait() async {
        if released { return }
        await withCheckedContinuation { waiter = $0 }
    }

    func release() {
        released = true
        waiter?.resume()
        waiter = nil
    }
}

extension MediaFileActionControllerTests {
    @Test func aSuccessfulOwnSaveDoesNotRejectTheFollowingRename() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("original.txt")
        try Data("content".utf8).write(to: source)
        let viewer = textViewer()
        viewer.open([source, directory.appendingPathComponent("second.txt")])
        try await waitUntil(timeout: .seconds(4)) { viewer.committedAssetURL == source }
        let asset = try #require(viewer.visibleFileContext?.asset)
        let presentation = try #require(viewer.currentTextPresentation)
        let document = try #require(presentation.document)
        presentation.beginEditTransition()
        document.replaceSource("own pending edit", composing: true)
        let manager = RecordingMediaFileManager()
        var errors: [String] = []
        let actions = MediaFileActionController(
            workspace: RecordingMediaFileWorkspace(), fileManager: manager, pasteboard: RecordingMediaFilePasteboard(),
            errorPresenter: { _, message in errors.append(message) }
        )
        actions.rename(asset, to: "changed.txt", viewer: viewer)
        try await waitUntil { !errors.isEmpty || manager.move != nil }
        #expect(errors.isEmpty)
        #expect(manager.move == FileMove(source: source, destination: directory.appendingPathComponent("changed.txt")))
        #expect(try Data(contentsOf: source) == Data("own pending edit".utf8))
        withExtendedLifetime(actions) {}
    }
}
