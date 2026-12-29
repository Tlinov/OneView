import AppKit
@testable import OneView
import Testing
@preconcurrency import WebKit

@Suite(.serialized)
struct TextDocumentSourceSynchronizationTests {
    @MainActor
    @Test func missingDeltasShareASnapshotAndCatchUpWithEditsDuringTheRequest() async throws {
        let fixture = SourceRepairFixture()
        for revision in 2 ... 101 {
            fixture.gap(revision)
        }
        try await fixture.wait { !fixture.requests.isEmpty }
        for revision in 102 ... 201 {
            fixture.gap(revision)
        }
        fixture.reply(0, revision: 101, source: "текст\r\n🌗")
        try await fixture.wait { fixture.requests.count >= 2 }
        #expect(fixture.requests.map(\.known) == [0, 101])
        #expect(fixture.document.source == "текст\r\n🌗")
        fixture.reply(1, revision: 201, source: "текст\r\n🌗!")
        try await fixture.wait { fixture.bridge.pendingSourceRepair == nil }
        #expect(fixture.requests.count == 2)
        #expect(fixture.bridge.lastRendererRevision == 201)
        #expect(fixture.document.sourceRevision == 2)
        fixture.bridge.receiveSourceChange([
            "documentID": "active", "revision": 202, "baseRevision": 201,
            "changes": [["from": 10, "to": 10, "insert": "?"]],
        ], in: fixture.webView)
        #expect(fixture.document.source == "текст\r\n🌗!?")
        #expect(fixture.bridge.lastRendererRevision == 202)
        #expect(fixture.bridge.pendingSourceRepair == nil)
    }

    @MainActor
    @Test func explicitFreezeCanFinishAheadOfAnOlderRepair() async throws {
        let fixture = SourceRepairFixture()
        fixture.gap(2)
        try await fixture.wait { !fixture.requests.isEmpty }
        let freeze = Task {
            await fixture.bridge.synchronizeActiveSource(
                in: fixture.webView, freezing: true,
                deadline: PresentationReadinessClock.continuous.deadline(after: .seconds(2))
            )
        }
        try await fixture.wait { fixture.requests.count >= 2 }
        #expect(fixture.requests.map(\.freezing) == [false, true])
        fixture.reply(1, revision: 4, source: "frozen")
        #expect(await freeze.value)
        fixture.reply(0, revision: 2, source: "stale")
        try await fixture.wait { fixture.bridge.pendingSourceRepair == nil }
        #expect(fixture.document.source == "frozen")
        #expect(fixture.bridge.lastRendererRevision == 4)
    }

    @MainActor
    @Test func staleRepairStopsAndANewerNativeEditSurvivesItsSuccessor() async throws {
        let fixture = SourceRepairFixture()
        fixture.gap(2)
        try await fixture.wait { !fixture.requests.isEmpty }
        fixture.reply(0, revision: 0, source: "old")
        try await fixture.wait { fixture.bridge.pendingSourceRepair == nil }
        #expect(fixture.requests.count == 1)
        fixture.gap(3)
        try await fixture.wait { fixture.requests.count >= 2 }
        fixture.document.replaceSource("external")
        fixture.reply(1, revision: 3, source: "renderer")
        try await fixture.wait { fixture.bridge.pendingSourceRepair == nil }
        #expect(fixture.document.source == "external")
    }
}

@MainActor
private final class SourceRepairFixture {
    struct Request {
        let known: Int
        let freezing: Bool
        let completion: WebKitFrameProbe.JavaScriptCompletion
    }

    let document = EditableTextDocument(url: URL(fileURLWithPath: "/note.md"), format: .markdown, source: "")
    let webView = WKWebView()
    var requests: [Request] = []
    lazy var bridge = TextDocumentBridgeCoordinator(
        frameProbe: WebKitFrameProbe(asyncJavaScriptStarter: { [weak self] _, _, arguments, completion in
            self?.requests.append(Request(
                known: arguments["knownRevision"] as? Int ?? -1,
                freezing: arguments["freezing"] as? Bool == true,
                completion: completion
            ))
        })
    )

    init() {
        bridge.activeDocumentID = "active"
        bridge.activeDocument = document
        bridge.lastSeenSourceRevision = 0
        bridge.editingGate.showCommittedDocument("active")
        bridge.editingGate.updateCurrent(documentID: "active", acceptsEdits: true, in: webView)
    }

    func gap(_ revision: Int) {
        bridge.receiveSourceChange([
            "documentID": "active", "revision": revision, "baseRevision": revision - 1,
        ], in: webView)
    }

    func reply(_ index: Int, revision: Int, source: String) {
        requests[index].completion(.success(["documentID": "active", "revision": revision, "source": source]))
    }

    func wait(until condition: () -> Bool) async throws {
        let deadline = PresentationReadinessClock.continuous.deadline(after: .seconds(1))
        while !condition() {
            try deadline.check()
            await Task.yield()
        }
    }
}
