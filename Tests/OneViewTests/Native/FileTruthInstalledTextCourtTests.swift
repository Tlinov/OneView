import AppKit
import Foundation
@testable import OneView
@testable import OneViewApplication
import Testing

@MainActor
struct FileTruthInstalledTextCourtTests {
    @Test func renameTargetsAWhileTextBIsInstalledUnderItsCover() async throws {
        let fixture = try InstalledTextFileTruthFixture()
        defer { fixture.remove() }
        let factory = InstalledTextFileTruthFactory(fixture: fixture)
        let viewer = ViewerModel(candidateFactory: factory.candidateFactory)
        viewer.requirePresentationMountReceipts()
        let window = mount(factory.presentation)
        NativeTestApplication.order(window)
        defer {
            factory.presentation.invalidate()
            window.orderOut(nil)
        }

        viewer.open([fixture.firstURL, fixture.secondURL])
        try await eventually("the mounted A candidate") {
            viewer.presentationHandoff != nil
                && viewer.currentTextDocument?.url == fixture.firstURL
        }
        try mountCurrent(in: viewer)

        viewer.showNext()
        try await factory.waitUntilSecondDocumentIsInstalled()
        let installed = try await MermaidDiagramIntegrationHarness.waitForState(
            factory.presentation.surface.renderingView,
            description: "installed text B under the A cover",
            requiresNativeCommit: false
        ) {
            $0.source == fixture.secondSource && !$0.installedDocumentID.isEmpty
        }
        let context = try #require(viewer.visibleFileContext)
        let target = try #require(viewer.fileMutationTarget(for: context.asset))

        #expect(installed.source == fixture.secondSource)
        #expect(factory.presentation.document?.url == fixture.firstURL)
        #expect(factory.presentation.surface.hasTransitionCover)
        #expect(viewer.visibleFileContext?.asset.url == fixture.firstURL)
        #expect(viewer.pendingAsset?.url == fixture.secondURL)
        #expect(await viewer.prepareForFileMutation(target))

        #expect(viewer.accept(.moved(target, destinationURL: fixture.renamedFirstURL)))
        #expect(viewer.visibleFileContext?.asset.url == fixture.renamedFirstURL)
        #expect(factory.presentation.document?.url == fixture.renamedFirstURL)
        #expect(factory.presentation.hasPrepared(factory.secondDocument))
        #expect(factory.presentation.surface.hasTransitionCover)
        #expect(factory.requestCount(for: fixture.secondURL) == 1)

        factory.releaseSecondDocument()
        try await eventually("the accepted text B") {
            viewer.visibleFileContext?.asset.url == fixture.secondURL
                && viewer.currentTextDocument === factory.secondDocument
        }
        #expect(!factory.presentation.surface.hasTransitionCover)
        #expect(viewer.presentationHandoff == nil)
        #expect(factory.requestCount(for: fixture.secondURL) == 1)
    }

    private func mount(_ presentation: TextPresentationController) -> NSWindow {
        let frame = CGRect(x: 0, y: 0, width: 720, height: 520)
        let host = PresentationPreparationHostView(frame: frame)
        host.mount(.text(presentation))
        let window = NSWindow(
            contentRect: frame,
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.contentView = host
        return window
    }

    private func mountCurrent(in viewer: ViewerModel) throws {
        guard case let .presented(asset, presentation) = viewer.state else {
            Issue.record("Expected a mountable text presentation")
            return
        }
        #expect(viewer.presentationDidMount(asset: asset, presentation: presentation))
    }

    private func eventually(
        _ description: String,
        timeout: Duration = .seconds(5),
        condition: @escaping @MainActor () -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            if condition() { return }
            await Task.yield()
        }
        Issue.record("Timed out waiting for \(description)")
        throw InstalledTextFileTruthError.timedOut
    }
}

@MainActor
private final class InstalledTextFileTruthFactory {
    let presentation = TextPresentationController(firstFrameProof: { _ in })
    let secondDocument: EditableTextDocument

    private let fixture: InstalledTextFileTruthFixture
    private let secondGate = InstalledTextFileTruthGate()
    private var requests: [URL: Int] = [:]

    init(fixture: InstalledTextFileTruthFixture) {
        self.fixture = fixture
        secondDocument = fixture.makeDocument(
            url: fixture.secondURL,
            source: fixture.secondSource
        )
    }

    lazy var candidateFactory = PresentationCandidateFactory(
        buildOverride: { [unowned self] asset, options in
            let url = asset.url.standardizedFileURL
            requests[url, default: 0] += 1
            let document = if url == fixture.secondURL.standardizedFileURL {
                secondDocument
            } else {
                fixture.makeDocument(url: fixture.firstURL, source: fixture.firstSource)
            }
            let reusesController = options.textPresentation === presentation
            return PresentationCandidate(
                asset: asset,
                presentation: .text(presentation),
                mountsPendingSurface: !reusesController,
                preparation: { [presentation, secondGate, fixture] in
                    try await presentation.prepareReplacement(document)
                    if url == fixture.secondURL.standardizedFileURL {
                        try await secondGate.wait()
                    }
                },
                commitPreparation: { [presentation] in
                    try await presentation.acknowledgePreparedReplacement(document)
                },
                commit: { [presentation] in
                    try presentation.completePreparedReplacement(document)
                    presentation.endEditTransition(allowsEditing: true)
                    presentation.update(allowsEditing: true, behavior: .staging)
                },
                discard: { [presentation] in
                    await presentation.discardPreparedReplacement()
                    if !reusesController { presentation.invalidate() }
                }
            )
        }
    )

    func waitUntilSecondDocumentIsInstalled() async throws {
        try await secondGate.waitUntilBlocked()
    }

    func releaseSecondDocument() {
        secondGate.release()
    }

    func requestCount(for url: URL) -> Int {
        requests[url.standardizedFileURL, default: 0]
    }
}

@MainActor
private final class InstalledTextFileTruthGate {
    private var isBlocked = false
    private var isReleased = false
    private var waiter: (UUID, CheckedContinuation<Void, Error>)?

    func wait() async throws {
        isBlocked = true
        guard !isReleased else { return }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if isReleased {
                    continuation.resume()
                } else if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    waiter = (id, continuation)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancel(id: id) }
        }
    }

    func waitUntilBlocked() async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(5))
        while !isBlocked, clock.now < deadline {
            await Task.yield()
        }
        guard isBlocked else { throw InstalledTextFileTruthError.timedOut }
    }

    func release() {
        isReleased = true
        waiter?.1.resume()
        waiter = nil
    }

    private func cancel(id: UUID) {
        guard waiter?.0 == id else { return }
        waiter?.1.resume(throwing: CancellationError())
        waiter = nil
    }
}

private struct InstalledTextFileTruthFixture {
    let directory: URL
    let firstURL: URL
    let secondURL: URL
    let renamedFirstURL: URL
    let firstSource = "# Text A"
    let secondSource = "# Text B"

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-installed-text-file-truth-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        firstURL = directory.appendingPathComponent("A.md")
        secondURL = directory.appendingPathComponent("B.md")
        renamedFirstURL = directory.appendingPathComponent("A-renamed.md")
        try Data(firstSource.utf8).write(to: firstURL)
        try Data(secondSource.utf8).write(to: secondURL)
    }

    @MainActor
    func makeDocument(url: URL, source: String) -> EditableTextDocument {
        EditableTextDocument(
            url: url,
            format: .markdown,
            source: source,
            writer: { _, _ in }
        )
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }
}

private enum InstalledTextFileTruthError: Error {
    case timedOut
}
