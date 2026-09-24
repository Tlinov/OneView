import Foundation
@testable import OneView
@testable import OneViewApplication
import Testing

struct ViewerChromeTests {
    @MainActor
    @Test func positionLabelUsesTheAcceptedFileContext() {
        let asset = ImageAsset(url: URL(fileURLWithPath: "/tmp/accepted.png"))
        let first = ViewerModel.VisibleFileContext(
            asset: asset,
            browsingSessionID: UUID(),
            catalogIndex: 0,
            catalogCount: 2
        )
        let second = ViewerModel.VisibleFileContext(
            asset: asset,
            browsingSessionID: UUID(),
            catalogIndex: 1,
            catalogCount: 2
        )
        let unresolved = ViewerModel.VisibleFileContext(
            asset: asset,
            browsingSessionID: UUID(),
            catalogIndex: nil,
            catalogCount: 2
        )

        #expect(ViewerFileHeader.positionLabel(context: first) == OneViewL10n.string("viewer.file_position", 1, 2))
        #expect(ViewerFileHeader.positionLabel(context: second) == OneViewL10n.string("viewer.file_position", 2, 2))
        #expect(ViewerFileHeader.positionLabel(context: unresolved) == nil)
        #expect(ViewerFileHeader.positionLabel(context: nil) == nil)
    }

    @Test func textChromeCountsVisibleWords() {
        #expect(TextDocumentWordCount.count(in: "Heading\nBold italic") == 3)
        #expect(TextDocumentWordCount.count(in: "  \n\t") == 0)
    }

    @MainActor
    @Test func aSingleFileDoesNotShowAnAmbiguousOneOfOneCounter() {
        let context = ViewerModel.VisibleFileContext(
            asset: ImageAsset(url: URL(fileURLWithPath: "/tmp/only.pdf")),
            browsingSessionID: UUID(),
            catalogIndex: 0,
            catalogCount: 1
        )
        #expect(ViewerFileHeader.positionLabel(context: context) == nil)
    }

    @Test func playbackCapabilitiesChooseTheirOwningChrome() {
        #expect(ViewerPlaybackChromePolicy.placement(
            for: .discreteFrames(count: 2)
        ) == .playbackOverlay)
        #expect(ViewerPlaybackChromePolicy.placement(for: .authored) == .playbackOverlay)
        #expect(ViewerPlaybackChromePolicy.placement(for: .continuous) == .playbackOverlay)
        #expect(ViewerPlaybackChromePolicy.placement(for: nil) == .none)
    }

    @Test func videoTimeFormattingKeepsAStableClockShape() {
        #expect(PlaybackTimeFormatter.string(seconds: 0) == "0:00")
        #expect(PlaybackTimeFormatter.string(seconds: 82.9) == "1:22")
        #expect(PlaybackTimeFormatter.string(seconds: 3661) == "1:01:01")
        #expect(PlaybackTimeFormatter.string(seconds: .nan) == "0:00")
    }
}
