import AppKit
import Combine
@testable import OneView
import SwiftUI
import Testing

/// Test-only raw-source adapter. Production code prepares text exclusively
/// through `PresentationCandidateFactory`; fixtures use the same controller
/// prepare/commit/discard contract without adding another runtime owner.
struct TextDocumentFixtureView: NSViewRepresentable {
    let source: String
    let presentationProfile: TextDocumentPresentationProfile
    let documentURL: URL
    let viewportMemory: TextDocumentViewportMemory
    let readinessPolicy: TextPresentationReadinessPolicy
    let isEditable: Bool
    let command: ViewerControls.Event?
    let windowScaler: TextDocumentWindowScaler
    let horizontalNavigationEnabled: Bool
    let canNavigateHorizontally: (NavigationDirection) -> Bool
    let navigateHorizontally: (NavigationDirection) -> Void
    let replaceSource: @MainActor (String) -> Bool

    init(
        source: String,
        presentationProfile: TextDocumentPresentationProfile,
        documentURL: URL,
        viewportMemory: TextDocumentViewportMemory = TextDocumentViewportMemory(),
        readinessPolicy: TextPresentationReadinessPolicy = .production,
        isEditable: Bool,
        command: ViewerControls.Event? = nil,
        windowScaler: TextDocumentWindowScaler = .inert,
        horizontalNavigationEnabled: Bool = true,
        canNavigateHorizontally: @escaping (NavigationDirection) -> Bool = { _ in true },
        navigateHorizontally: @escaping (NavigationDirection) -> Void = { _ in },
        replaceSource: @escaping @MainActor (String) -> Bool
    ) {
        self.source = source
        self.presentationProfile = presentationProfile
        self.documentURL = documentURL
        self.viewportMemory = viewportMemory
        self.readinessPolicy = readinessPolicy
        self.isEditable = isEditable
        self.command = command
        self.windowScaler = windowScaler
        self.horizontalNavigationEnabled = horizontalNavigationEnabled
        self.canNavigateHorizontally = canNavigateHorizontally
        self.navigateHorizontally = navigateHorizontally
        self.replaceSource = replaceSource
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(
            viewportMemory: viewportMemory,
            readinessPolicy: readinessPolicy
        )
    }

    func makeNSView(context: Context) -> NSView {
        context.coordinator.presentation.canvasView
    }

    func updateNSView(_: NSView, context: Context) {
        context.coordinator.update(
            signature: Signature(
                source: source,
                profile: presentationProfile,
                url: documentURL.standardizedFileURL,
                isEditable: isEditable
            ),
            replaceSource: replaceSource,
            behavior: TextDocumentSurfaceBehavior(
                command: command,
                windowScaler: windowScaler,
                horizontalNavigationEnabled: horizontalNavigationEnabled,
                canNavigateHorizontally: canNavigateHorizontally,
                navigateHorizontally: navigateHorizontally
            )
        )
    }

    static func dismantleNSView(_: NSView, coordinator: Coordinator) {
        coordinator.invalidate()
    }
}

extension TextDocumentFixtureView {
    struct Signature: Equatable {
        let source: String
        let profile: TextDocumentPresentationProfile
        let url: URL
        let isEditable: Bool
    }

    @MainActor
    final class Coordinator {
        let presentation: TextPresentationController

        private var signature: Signature?
        private var sourceObservation: AnyCancellable?
        private var revision: UInt64 = 0
        private var task: Task<Void, Never>?

        init(
            viewportMemory: TextDocumentViewportMemory,
            readinessPolicy: TextPresentationReadinessPolicy
        ) {
            presentation = TextPresentationController(
                viewportMemory: viewportMemory,
                readinessPolicy: readinessPolicy
            )
        }

        func update(
            signature: Signature,
            replaceSource: @escaping @MainActor (String) -> Bool,
            behavior: TextDocumentSurfaceBehavior
        ) {
            guard self.signature != signature else {
                presentation.update(allowsEditing: signature.isEditable, behavior: behavior)
                return
            }
            self.signature = signature
            revision &+= 1
            let expectedRevision = revision
            task?.cancel()
            let document = EditableTextDocument(
                url: signature.url,
                format: signature.profile.fixtureFormat,
                source: signature.source,
                writer: { _, _ in }
            )
            task = Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    try await presentation.prepareReplacement(
                        document,
                        allowsEditing: signature.isEditable
                    )
                    try Task.checkCancellation()
                    guard revision == expectedRevision else {
                        await presentation.discardPreparedReplacement()
                        return
                    }
                    try await presentation.commitPreparedReplacement(document)
                    sourceObservation = document.$sourceRevision.dropFirst().sink { _ in
                        _ = replaceSource(document.source)
                    }
                    presentation.update(
                        allowsEditing: signature.isEditable,
                        behavior: behavior
                    )
                } catch is CancellationError {
                    // A newer fixture update owns the same presentation now.
                } catch {
                    guard revision == expectedRevision else { return }
                    Issue.record("Text fixture failed to prepare: \(String(reflecting: error))")
                }
            }
        }

        func invalidate() {
            revision &+= 1
            task?.cancel()
            task = nil
            sourceObservation = nil
            presentation.invalidate()
        }
    }
}

extension TextDocumentPresentationProfile {
    var fixtureFormat: TextDocumentFormat {
        switch self {
        case .markdown:
            .markdown
        case .mermaid:
            .mermaid
        case let .source(syntax):
            .source(syntax)
        }
    }
}
