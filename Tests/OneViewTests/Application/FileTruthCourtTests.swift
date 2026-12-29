import AppKit
import Combine
import CoreGraphics
import Foundation
@testable import OneView
@testable import OneViewApplication
import Testing

@MainActor
struct FileTruthCourtTests {
    @Test func fileIdentityChangesOnlyAfterTheMatchingMountReceipt() async throws {
        let recorder = try FileTruthRecorder(image: #require(onePixelImage()))
        let fixture = try await mountedFixture(recorder: recorder)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let hostingView = NSView(frame: window.contentView?.bounds ?? .zero)
        let material = ViewerWindowMaterialController(size: CGSize(width: 640, height: 480))
        let binding = ViewerWindowBinding(
            viewer: fixture.viewer,
            window: window,
            windowMaterial: material,
            hostingView: hostingView,
            mountPending: { _ in },
            stateDidChange: { _ in },
            presentationStateDidChange: { _, _, _ in },
            displayDidChange: {},
            manualResizeDidEnd: {}
        )

        fixture.viewer.showNext()
        try await eventually {
            fixture.viewer.presentationHandoff != nil
                && fixture.viewer.presentedAsset?.url == fixture.secondURL
        }

        #expect(fixture.viewer.selectedIndex == 1)
        #expect(fixture.viewer.visibleFileContext?.asset.url == fixture.firstURL)
        #expect(fixture.viewer.visibleFileContext?.position == 1)
        #expect(window.title == fixture.firstURL.lastPathComponent)
        #expect(hostingView.accessibilityLabel() == fixture.firstURL.lastPathComponent)

        try mountCurrent(in: fixture.viewer)

        #expect(fixture.viewer.visibleFileContext?.asset.url == fixture.secondURL)
        #expect(fixture.viewer.visibleFileContext?.position == 2)
        #expect(window.title == fixture.secondURL.lastPathComponent)
        #expect(hostingView.accessibilityLabel() == fixture.secondURL.lastPathComponent)
        withExtendedLifetime(binding) {}
    }

    @Test(arguments: [true, false])
    func renamePreservesThePendingSuccessorAndRetargetsTheMountedFile(
        successorSucceeds: Bool
    ) async throws {
        let preparation = FileTruthGate()
        let recorder = try FileTruthRecorder(
            image: #require(onePixelImage()),
            preparationGates: [.init(name: "B.png", occurrence: 1): preparation]
        )
        let fixture = try await mountedFixture(recorder: recorder)
        let initial = try #require(fixture.viewer.visibleFileContext)
        let target = try #require(fixture.viewer.fileMutationTarget(for: initial.asset))
        let initialSessionID = initial.asset.presentationSessionID
        let initialPlayback = try #require(fixture.viewer.presentedRaster?.playbackSession)
        let renamedURL = fixture.firstURL.deletingLastPathComponent()
            .appendingPathComponent("A-renamed.png")

        fixture.viewer.showNext()
        try await eventually { preparation.hasWaiter }

        #expect(fixture.viewer.accept(.moved(target, destinationURL: renamedURL)))
        #expect(fixture.viewer.visibleFileContext?.asset.url == renamedURL)
        #expect(fixture.viewer.visibleFileContext?.asset.presentationSessionID == initialSessionID)
        #expect(fixture.viewer.presentedRaster?.playbackSession === initialPlayback)
        #expect(recorder.requestCount(named: "B.png") == 1)
        #expect(fixture.viewer.selectedIndex == 1)

        if successorSucceeds {
            preparation.succeed()
            try await eventually { fixture.viewer.presentationHandoff != nil }
            #expect(fixture.viewer.visibleFileContext?.asset.url == renamedURL)
            try mountCurrent(in: fixture.viewer)
            #expect(fixture.viewer.visibleFileContext?.asset.url == fixture.secondURL)
        } else {
            preparation.fail()
            try await eventually { fixture.viewer.replacementFailure != nil }
            #expect(fixture.viewer.visibleFileContext?.asset.url == renamedURL)
            #expect(fixture.viewer.presentedRaster?.playbackSession === initialPlayback)
        }

        #expect(recorder.requestCount(named: "B.png") == 1)
    }

    @Test func trashWaitsForPrecommitRetirementBeforeStartingOneSuccessor() async throws {
        let preparation = FileTruthGate()
        let discard = FileTruthGate()
        let key = FileTruthRequest(name: "B.png", occurrence: 1)
        let recorder = try FileTruthRecorder(
            image: #require(onePixelImage()),
            preparationGates: [key: preparation],
            discardGates: [key: discard]
        )
        let fixture = try await mountedFixture(recorder: recorder)
        let firstPlayback = try #require(fixture.viewer.presentedRaster?.playbackSession)

        fixture.viewer.showNext()
        try await eventually { preparation.hasWaiter }
        let target = try #require(
            fixture.viewer.visibleFileContext.flatMap {
                fixture.viewer.fileMutationTarget(for: $0.asset)
            }
        )

        #expect(fixture.viewer.accept(.removed(target)))
        #expect(fixture.viewer.isEmpty)
        #expect(fixture.viewer.visibleFileContext == nil)
        #expect(fixture.viewer.catalog.map(\.url) == [fixture.secondURL])
        #expect(recorder.requestCount(named: "B.png") == 1)
        try await eventually { recorder.retirementStarted.contains(key) }
        #expect(!firstPlayback.isInvalidated)

        discard.succeed()
        try await eventually {
            recorder.requestCount(named: "B.png") == 2
                && fixture.viewer.presentationHandoff != nil
        }
        #expect(firstPlayback.isInvalidated)
        try mountCurrent(in: fixture.viewer)
        #expect(fixture.viewer.visibleFileContext?.asset.url == fixture.secondURL)
        #expect(recorder.requestCount(named: "B.png") == 2)
    }

    @Test func trashRemovesACommittedHandoffWithoutRepublishingTheDeletedFile() async throws {
        let recorder = try FileTruthRecorder(image: #require(onePixelImage()))
        let fixture = try await mountedFixture(recorder: recorder)
        fixture.viewer.showNext()
        try await eventually { fixture.viewer.presentationHandoff != nil }
        let target = try #require(
            fixture.viewer.visibleFileContext.flatMap {
                fixture.viewer.fileMutationTarget(for: $0.asset)
            }
        )
        let interrupted = try #require(fixture.viewer.presentedRaster?.playbackSession)
        var observedVisibleURLs: [URL?] = []
        let observation = fixture.viewer.$state.combineLatest(
            fixture.viewer.$presentationHandoff
        )
        .sink { state, handoff in
            observedVisibleURLs.append(
                fixture.viewer.visibleFileContext(
                    state: state,
                    presentationHandoff: handoff
                )?.asset.url
            )
        }
        let outcomeStart = observedVisibleURLs.count

        #expect(fixture.viewer.accept(.removed(target)))
        #expect(fixture.viewer.isEmpty)
        #expect(fixture.viewer.presentationHandoff == nil)
        #expect(fixture.viewer.catalog.map(\.url) == [fixture.secondURL])
        #expect(!observedVisibleURLs.dropFirst(outcomeStart).contains(fixture.secondURL))

        try await eventually {
            interrupted.isInvalidated
                && recorder.requestCount(named: "B.png") == 2
                && fixture.viewer.presentationHandoff != nil
        }
        #expect(!recorder.retirementStarted.contains(
            FileTruthRequest(name: "B.png", occurrence: 1)
        ))
        try mountCurrent(in: fixture.viewer)
        #expect(fixture.viewer.visibleFileContext?.asset.url == fixture.secondURL)
        withExtendedLifetime(observation) {}
    }

    @Test func trashKeepsAnAlreadyAcceptedSuccessorWithoutReloadingIt() async throws {
        let recorder = try FileTruthRecorder(image: #require(onePixelImage()))
        let fixture = try await mountedFixture(recorder: recorder)
        fixture.viewer.showNext()
        try await eventually { fixture.viewer.presentationHandoff != nil }
        let target = try #require(
            fixture.viewer.visibleFileContext.flatMap {
                fixture.viewer.fileMutationTarget(for: $0.asset)
            }
        )
        try mountCurrent(in: fixture.viewer)
        let accepted = try #require(fixture.viewer.presentedRaster?.playbackSession)

        #expect(fixture.viewer.accept(.removed(target)))
        #expect(!fixture.viewer.isEmpty)
        #expect(fixture.viewer.visibleFileContext?.asset.url == fixture.secondURL)
        #expect(fixture.viewer.catalog.map(\.url) == [fixture.secondURL])
        #expect(recorder.requestCount(named: "B.png") == 1)
        #expect(!accepted.isInvalidated)
    }

    @Test func trashPublishesAKnownSuccessorFailureWithoutReloadingIt() async throws {
        let preparation = FileTruthGate()
        let recorder = try FileTruthRecorder(
            image: #require(onePixelImage()),
            preparationGates: [.init(name: "B.png", occurrence: 1): preparation]
        )
        let fixture = try await mountedFixture(recorder: recorder)
        let firstPlayback = try #require(fixture.viewer.presentedRaster?.playbackSession)
        fixture.viewer.showNext()
        try await eventually { preparation.hasWaiter }
        let target = try #require(
            fixture.viewer.visibleFileContext.flatMap {
                fixture.viewer.fileMutationTarget(for: $0.asset)
            }
        )
        preparation.fail()
        try await eventually { fixture.viewer.replacementFailure != nil }

        #expect(fixture.viewer.accept(.removed(target)))
        guard case let .failed(asset, _) = fixture.viewer.state else {
            Issue.record("Expected the known successor failure")
            return
        }
        #expect(asset.url == fixture.secondURL)
        #expect(fixture.viewer.catalog.map(\.url) == [fixture.secondURL])
        #expect(recorder.requestCount(named: "B.png") == 1)
        try await eventually { firstPlayback.isInvalidated }
    }

    @Test func aMutationOutcomeCannotRewriteANewerBrowsingSession() async throws {
        let recorder = try FileTruthRecorder(image: #require(onePixelImage()))
        let fixture = try await mountedFixture(recorder: recorder)
        let oldContext = try #require(fixture.viewer.visibleFileContext)
        let target = try #require(fixture.viewer.fileMutationTarget(for: oldContext.asset))
        let destinationURL = fixture.firstURL.deletingLastPathComponent()
            .appendingPathComponent("A-after-session-change.png")
        fixture.viewer.pageMemory.remember(7, for: fixture.firstURL)
        fixture.viewer.textDocumentViewportMemory.remember(42, for: fixture.firstURL)

        let nextURLs = ["C.png", "D.png"].map {
            fixture.firstURL.deletingLastPathComponent().appendingPathComponent($0)
        }
        fixture.viewer.open(nextURLs)
        try await eventually {
            fixture.viewer.presentationHandoff != nil
                && fixture.viewer.presentedAsset?.url == nextURLs[0]
        }
        try mountCurrent(in: fixture.viewer)

        #expect(!fixture.viewer.accept(.moved(target, destinationURL: destinationURL)))
        #expect(fixture.viewer.catalog.map(\.url) == nextURLs)
        #expect(fixture.viewer.visibleFileContext?.asset.url == nextURLs[0])
        #expect(fixture.viewer.pageMemory.page(for: destinationURL) == 7)
        #expect(fixture.viewer.pageMemory.page(for: fixture.firstURL) == nil)
        #expect(fixture.viewer.textDocumentViewportMemory.offset(for: destinationURL) == 42)
        #expect(fixture.viewer.textDocumentViewportMemory.offset(for: fixture.firstURL) == 0)
    }

    private func mountedFixture(recorder: FileTruthRecorder) async throws -> FileTruthFixture {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-file-truth-\(UUID().uuidString)", isDirectory: true)
        let firstURL = directory.appendingPathComponent("A.png")
        let secondURL = directory.appendingPathComponent("B.png")
        let viewer = ViewerModel(candidateFactory: recorder.factory)
        viewer.requirePresentationMountReceipts()
        viewer.open([firstURL, secondURL])
        try await eventually {
            viewer.presentationHandoff != nil && viewer.presentedAsset?.url == firstURL
        }
        try mountCurrent(in: viewer)
        return FileTruthFixture(
            viewer: viewer,
            firstURL: firstURL,
            secondURL: secondURL
        )
    }

    private func mountCurrent(in viewer: ViewerModel) throws {
        guard case let .presented(asset, presentation) = viewer.state else {
            Issue.record("Expected a mountable presentation")
            return
        }
        #expect(viewer.presentationDidMount(asset: asset, presentation: presentation))
    }

    private func eventually(
        timeout: Duration = .seconds(2),
        _ condition: @escaping @MainActor () -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            if condition() { return }
            await Task.yield()
        }
        throw FileTruthCourtError.timedOut
    }

    private func onePixelImage() -> CGImage? {
        let context = CGContext(
            data: nil,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
        context?.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        context?.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        return context?.makeImage()
    }
}

extension FileTruthCourtTests {
    @Test func folderRefreshUsesAUniqueURLFallbackAndRejectsAmbiguity() async throws {
        let recorder = try FileTruthRecorder(image: #require(onePixelImage()))
        let fixture = try await mountedFixture(recorder: recorder)
        let menuController = OneViewMenuController(
            viewer: fixture.viewer,
            controls: ViewerControls()
        )
        let fileMenu = try #require(
            menuController.makeMainMenu()
                .item(withTitle: OneViewL10n.string("menu.file"))?.submenu
        )
        let reveal = try #require(
            fileMenu.item(withTitle: OneViewL10n.string("menu.file.reveal"))
        )
        let rename = try #require(
            fileMenu.item(withTitle: OneViewL10n.string("menu.file.rename"))
        )
        let trash = try #require(
            fileMenu.item(withTitle: OneViewL10n.string("menu.file.trash"))
        )
        let visibleAsset = try #require(fixture.viewer.visibleFileContext?.asset)
        let recreated = ImageAsset(url: fixture.firstURL)
        let sibling = ImageAsset(url: fixture.secondURL)
        fixture.viewer.publishCatalog([recreated, sibling])

        #expect(recreated.presentationSessionID != visibleAsset.presentationSessionID)
        #expect(fixture.viewer.visibleFileContext?.catalogIndex == 0)
        #expect(fixture.viewer.fileMutationTarget(for: visibleAsset) != nil)
        #expect(menuController.validateMenuItem(reveal))
        #expect(menuController.validateMenuItem(rename))
        #expect(menuController.validateMenuItem(trash))

        fixture.viewer.publishCatalog([
            ImageAsset(url: fixture.firstURL),
            ImageAsset(url: fixture.firstURL),
            sibling,
        ])
        #expect(fixture.viewer.visibleFileContext?.catalogIndex == nil)
        #expect(fixture.viewer.fileMutationTarget(for: visibleAsset) == nil)
        #expect(menuController.validateMenuItem(reveal))
        #expect(!menuController.validateMenuItem(rename))
        #expect(!menuController.validateMenuItem(trash))
    }
}

extension FileTruthCourtTests {
    @Test func cancellingNavigationRetainsTheCompletedRenameInTheExplicitSelection() async throws {
        let gate = FileTruthGate()
        defer { gate.succeed() }
        let recorder = try FileTruthRecorder(
            image: #require(onePixelImage()),
            preparationGates: [.init(name: "B.png", occurrence: 1): gate]
        )
        let fixture = try await mountedFixture(recorder: recorder)
        let viewer = fixture.viewer
        let first = try #require(viewer.visibleFileContext?.asset)
        let renamed = fixture.firstURL.deletingLastPathComponent().appendingPathComponent("C.png")
        viewer.showNext()
        try await eventually { gate.hasWaiter }
        try #require(viewer.acceptMovedFile(first, to: renamed))
        viewer.cancelOpening()

        #expect(viewer.visibleFileContext?.asset.url == renamed)
        #expect(viewer.selectedAsset?.url == renamed)
        #expect(viewer.selectedAsset?.presentationSessionID == first.presentationSessionID)
        #expect(viewer.catalog.map(\.url) == [renamed, fixture.secondURL])
        try await eventually { !gate.hasWaiter }
    }

    @Test func cancellingBeforeMountNeverPublishesTheUnconfirmedFile() async throws {
        let recorder = try FileTruthRecorder(image: #require(onePixelImage()))
        let fixture = try await mountedFixture(recorder: recorder)
        let viewer = fixture.viewer
        viewer.showNext()
        try await eventually { viewer.presentationHandoff != nil && viewer.presentedAsset?.url == fixture.secondURL }
        var events: [URL?] = []
        let observation = viewer.$state.combineLatest(viewer.$presentationHandoff).sink { state, handoff in
            events.append(viewer.visibleFileContext(state: state, presentationHandoff: handoff)?.asset.url)
        }
        viewer.cancelOpening()
        observation.cancel()

        #expect(events.count >= 2)
        #expect(events.allSatisfy { $0 == fixture.firstURL })
        #expect(viewer.visibleFileContext?.asset.url == fixture.firstURL)
        #expect(viewer.presentationHandoff == nil)
    }

    @Test func nextVisitsEachOccurrenceOfARepeatedURLBeforeTheNextFile() async throws {
        let recorder = try FileTruthRecorder(image: #require(onePixelImage()))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let first = directory.appendingPathComponent("A.png")
        let second = directory.appendingPathComponent("B.png")
        let viewer = ViewerModel(candidateFactory: recorder.factory)
        viewer.requirePresentationMountReceipts()
        viewer.open([first, first, second])
        for index in 0 ..< 3 {
            if index != 0 { viewer.showNext() }
            try await eventually { viewer.presentationHandoff != nil }
            try mountCurrent(in: viewer)
            try #require(viewer.catalog.count == 3)
            #expect(viewer.selectedIndex == index)
            let expected = viewer.catalog[index].presentationSessionID
            #expect(viewer.visibleFileContext?.asset.presentationSessionID == expected)
            #expect(viewer.visibleFileContext?.position == index + 1)
        }
        #expect(recorder.requests.map(\.name) == ["A.png", "A.png", "B.png"])
    }
}

extension FileTruthCourtTests {
    @Test func aFileActionNamesTheSymlinkEvenWhenItPointsToTheSameDocument() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("source.png")
        let link = directory.appendingPathComponent("link.png")
        try Data("source".utf8).write(to: source)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
        let recorder = try FileTruthRecorder(image: #require(onePixelImage()))
        let viewer = ViewerModel(candidateFactory: recorder.factory)
        viewer.open([link, source])
        try await eventually { viewer.committedAssetURL == link }
        let asset = try #require(viewer.visibleFileContext?.asset)
        let target = try #require(viewer.fileMutationTarget(for: asset))
        try Data("edited".utf8).write(to: source, options: .atomic)
        try viewer.verifyFileAction(target)
        try FileManager.default.moveItem(at: link, to: directory.appendingPathComponent("old-link.png"))
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
        #expect(throws: FileActionError.self) { try viewer.verifyFileAction(target) }
    }
}
