import AppKit
import Foundation
@testable import OneView
import SwiftUI
import Testing
import WebKit

struct TextDocumentChange {
    let source: String
    let profile: TextDocumentPresentationProfile
    let url: URL
}

@MainActor
final class TextRuntimeInput: ObservableObject {
    @Published var source: String
    @Published var profile: TextDocumentPresentationProfile
    @Published var url: URL

    init(source: String, profile: TextDocumentPresentationProfile, url: URL) {
        self.source = source
        self.profile = profile
        self.url = url
    }

    func publish(source: String, profile: TextDocumentPresentationProfile, url: URL) {
        self.source = source
        self.profile = profile
        self.url = url
    }
}

struct TextRuntimeHarness: View {
    @ObservedObject var input: TextRuntimeInput

    var body: some View {
        TextDocumentFixtureView(
            source: input.source,
            presentationProfile: input.profile,
            documentURL: input.url,
            isEditable: true,
            replaceSource: { [weak input] source in
                input?.source = source
                return true
            }
        )
    }
}

@MainActor
final class LinkActionRecorder {
    private(set) var actions: [DocumentLinkAction] = []

    func record(_ action: DocumentLinkAction) {
        actions.append(action)
    }
}

@MainActor
final class TextCoordinatorFixture {
    let source: String
    let webView: TextDocumentWebView
    private let presentation: TextPresentationController
    private let window: NSWindow
    private var preparationTask: Task<Void, Never>?

    init(
        source: String,
        profile: TextDocumentPresentationProfile,
        fileExtension: String,
        referenceNavigator: DocumentReferenceNavigator
    ) throws {
        self.source = source
        presentation = TextPresentationController(
            referenceNavigator: referenceNavigator
        )
        webView = presentation.surface.renderingView
        presentation.canvasView.frame = CGRect(x: 0, y: 0, width: 720, height: 520)
        window = NSWindow(
            contentRect: presentation.canvasView.frame,
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.contentView = presentation.canvasView
        window.orderFrontRegardless()
        let document = EditableTextDocument(
            url: FileManager.default.temporaryDirectory
                .appendingPathComponent("oneview-link-\(UUID().uuidString).\(fileExtension)"),
            format: profile.fixtureFormat,
            source: source,
            writer: { _, _ in }
        )
        preparationTask = Task { @MainActor [weak presentation] in
            guard let presentation else { return }
            do {
                try await presentation.prepareReplacement(
                    document,
                    replaceSourceOverride: { _ in true }
                )
                try Task.checkCancellation()
                try await presentation.commitPreparedReplacement(document)
                presentation.update(behavior: .staging)
            } catch is CancellationError {
                // Fixture teardown owns cancellation.
            } catch {
                Issue.record("Text coordinator fixture failed: \(error.localizedDescription)")
            }
        }
    }

    func close() {
        preparationTask?.cancel()
        preparationTask = nil
        presentation.invalidate()
        window.orderOut(nil)
    }
}
