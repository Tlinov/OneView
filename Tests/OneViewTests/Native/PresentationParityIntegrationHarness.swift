import AppKit
import Combine
import Foundation
@testable import OneView
@testable import OneViewApplication

@MainActor
final class PresentationParityWindowHarness {
    private let parentController = NSViewController()
    private let renderer: EmbeddedPresentationRenderer
    private let window: NSWindow

    init() {
        renderer = EmbeddedPresentationRenderer(parentController: parentController)
        parentController.view = renderer.view
        window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 720, height: 520),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentViewController = parentController
        window.setContentSize(CGSize(width: 720, height: 520))
        parentController.view.frame = window.contentView?.bounds ?? window.contentLayoutRect
        NativeTestApplication.order(window)
        window.contentView?.layoutSubtreeIfNeeded()
    }

    func stage(_ presentation: PreparedPresentation?) -> Bool {
        renderer.stage(presentation)
        window.contentView?.layoutSubtreeIfNeeded()
        guard let presentation else { return false }
        guard let canvas = presentation.nativeCanvasView else { return false }
        return canvas.window === window && canvas.bounds.width > 0 && canvas.bounds.height > 0
    }

    func commit(_ presentation: PreparedPresentation, asset: ImageAsset) {
        renderer.commit(presentation, asset: asset, allowsEditing: false)
        window.contentView?.layoutSubtreeIfNeeded()
    }

    var hasExactContent: Bool {
        renderer.hasExactContent
    }

    func close() {
        renderer.clear()
        window.orderOut(nil)
        window.contentViewController = nil
    }
}

@MainActor
final class ViewerParityRecorder {
    private let viewer: ViewerModel
    private let harness: PresentationParityWindowHarness
    private var cancellables: Set<AnyCancellable> = []
    private var fixture: PresentationParityFixture?
    private var stageEvidence: PresentationParityStageEvidence?
    private var committedCapabilities: PresentationParityCapabilities?
    private var outgoingExactVisibleBeforeCommit = false
    private var handoffFinished = false

    private(set) var maximumCommittedCount = 0
    private(set) var maximumPendingCount = 0

    init(viewer: ViewerModel, harness: PresentationParityWindowHarness) {
        self.viewer = viewer
        self.harness = harness
        viewer.pending.$candidate.sink { [weak self] candidate in
            self?.pendingChanged(candidate)
        }.store(in: &cancellables)
        viewer.$state.sink { [weak self] state in
            self?.stateChanged(state)
        }.store(in: &cancellables)
    }

    func begin(_ fixture: PresentationParityFixture) {
        self.fixture = fixture
        stageEvidence = nil
        committedCapabilities = nil
        outgoingExactVisibleBeforeCommit = false
        handoffFinished = false
    }

    func waitForHandoff(of url: URL) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(16))
        while clock.now < deadline {
            if handoffFinished { return }
            if case let .failed(asset, message) = viewer.state, asset.url == url {
                throw PresentationParityIntegrationError.preparation(url, message)
            }
            if let failure = viewer.replacementFailure {
                guard failure.asset.url != url else {
                    throw PresentationParityIntegrationError.preparation(url, failure.message)
                }
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        let stateName = switch viewer.state {
        case .empty: "empty"
        case let .presented(asset, presentation):
            "presented:\(asset.url.lastPathComponent):\(presentation.parityFamily.rawValue)"
        case let .failed(asset, message):
            "failed:\(asset.url.lastPathComponent):\(message)"
        }
        throw PresentationParityIntegrationError.timeout(
            url,
            "state=\(stateName), pendingAsset=\(viewer.pendingAsset?.url.lastPathComponent ?? "nil"), "
                + "candidate=\(String(describing: viewer.pendingCandidate?.state)), "
                + "handoff=\(viewer.presentationHandoff == nil ? "nil" : "active"), "
                + "stage=\(stageEvidence == nil ? "nil" : "recorded")"
        )
    }

    func finish(_ fixture: PresentationParityFixture) throws -> PresentationParityObservation {
        guard self.fixture == fixture,
              let stageEvidence,
              let committedCapabilities,
              handoffFinished
        else {
            throw PresentationParityIntegrationError.incomplete(fixture.family)
        }
        let counts = viewer.presentationCounts
        return PresentationParityObservation(
            family: fixture.family,
            capabilities: committedCapabilities,
            pendingSurfaceExpected: stageEvidence.pendingSurfaceExpected,
            pendingSurfaceMountedInWindow: stageEvidence.pendingSurfaceMountedInWindow,
            outgoingFamilyWhilePending: stageEvidence.outgoingFamily,
            outgoingExactVisibleWhilePending: stageEvidence.outgoingExactVisible,
            outgoingExactVisibleBeforeCommit: outgoingExactVisibleBeforeCommit,
            committedCountWhilePending: stageEvidence.committedCount,
            pendingCountWhilePending: stageEvidence.pendingCount,
            committedCountAfterHandoff: counts.committed,
            pendingCountAfterHandoff: counts.pending
        )
    }

    func cancelObservation() {
        cancellables.removeAll()
    }

    private func pendingChanged(_ candidate: PresentationCandidate?) {
        guard let fixture, let candidate, candidate.asset.url == fixture.url else {
            if candidate == nil { _ = harness.stage(nil) }
            return
        }
        let committedCount = viewer.presentationCounts.committed
        let expected = candidate.mountsPendingSurface
        let mounted = harness.stage(expected ? candidate.presentation : nil)
        stageEvidence = PresentationParityStageEvidence(
            pendingSurfaceExpected: expected,
            pendingSurfaceMountedInWindow: mounted,
            outgoingFamily: viewer.committedFamily,
            outgoingExactVisible: harness.hasExactContent,
            committedCount: committedCount,
            pendingCount: 1
        )
        maximumCommittedCount = max(maximumCommittedCount, committedCount)
        maximumPendingCount = max(maximumPendingCount, 1)
    }

    private func stateChanged(_ state: ViewerModel.State) {
        guard let fixture,
              !handoffFinished,
              case let .presented(asset, presentation) = state,
              asset.url == fixture.url
        else { return }
        guard presentation.parityFamily == fixture.family else {
            return
        }
        committedCapabilities = PresentationParityCapabilities(presentation.capabilities)
        outgoingExactVisibleBeforeCommit = harness.hasExactContent
        harness.commit(presentation, asset: asset)
        Task { @MainActor [weak self] in
            guard let self, self.fixture?.url == asset.url else { return }
            let beforeReceipt = viewer.presentationCounts
            maximumCommittedCount = max(maximumCommittedCount, beforeReceipt.committed)
            maximumPendingCount = max(maximumPendingCount, beforeReceipt.pending)
            handoffFinished = viewer.presentationDidMount(
                asset: asset,
                presentation: presentation
            )
        }
    }
}

@MainActor
final class EmbeddedSessionHolder {
    weak var session: EmbeddedPresentationSession?
}

@MainActor
final class EmbeddedParityRecorder {
    private let holder: EmbeddedSessionHolder
    private let harness: PresentationParityWindowHarness
    private var fixture: PresentationParityFixture?
    private var stageEvidence: PresentationParityStageEvidence?
    private var committedCapabilities: PresentationParityCapabilities?
    private var outgoingExactVisibleBeforeCommit = false

    private(set) var maximumCommittedCount = 0
    private(set) var maximumPendingCount = 0

    init(holder: EmbeddedSessionHolder, harness: PresentationParityWindowHarness) {
        self.holder = holder
        self.harness = harness
    }

    func begin(_ fixture: PresentationParityFixture) {
        self.fixture = fixture
        stageEvidence = nil
        committedCapabilities = nil
        outgoingExactVisibleBeforeCommit = false
    }

    func stage(_ presentation: PreparedPresentation?) {
        guard let fixture,
              let session = holder.session,
              let candidate = session.pending,
              candidate.asset.url == fixture.url
        else {
            if holder.session?.pending == nil { _ = harness.stage(nil) }
            return
        }
        let snapshot = session.snapshot
        let expected = candidate.mountsPendingSurface
        let mounted = harness.stage(expected ? presentation : nil)
        stageEvidence = PresentationParityStageEvidence(
            pendingSurfaceExpected: expected,
            pendingSurfaceMountedInWindow: mounted,
            outgoingFamily: session.committed?.presentation.parityFamily,
            outgoingExactVisible: harness.hasExactContent,
            committedCount: snapshot.committedCount,
            pendingCount: snapshot.pendingCount
        )
        maximumCommittedCount = max(maximumCommittedCount, snapshot.committedCount)
        maximumPendingCount = max(maximumPendingCount, snapshot.pendingCount)
    }

    func commit(asset: ImageAsset, presentation: PreparedPresentation) {
        guard let fixture, asset.url == fixture.url else { return }
        committedCapabilities = PresentationParityCapabilities(presentation.capabilities)
        outgoingExactVisibleBeforeCommit = harness.hasExactContent
        harness.commit(presentation, asset: asset)
        if let snapshot = holder.session?.snapshot {
            maximumCommittedCount = max(maximumCommittedCount, snapshot.committedCount)
            maximumPendingCount = max(maximumPendingCount, snapshot.pendingCount)
        }
    }

    func finish(_ fixture: PresentationParityFixture) throws -> PresentationParityObservation {
        guard self.fixture == fixture,
              let stageEvidence,
              let committedCapabilities,
              let snapshot = holder.session?.snapshot,
              holder.session?.committed?.presentation.parityFamily == fixture.family
        else {
            throw PresentationParityIntegrationError.incomplete(fixture.family)
        }
        return PresentationParityObservation(
            family: fixture.family,
            capabilities: committedCapabilities,
            pendingSurfaceExpected: stageEvidence.pendingSurfaceExpected,
            pendingSurfaceMountedInWindow: stageEvidence.pendingSurfaceMountedInWindow,
            outgoingFamilyWhilePending: stageEvidence.outgoingFamily,
            outgoingExactVisibleWhilePending: stageEvidence.outgoingExactVisible,
            outgoingExactVisibleBeforeCommit: outgoingExactVisibleBeforeCommit,
            committedCountWhilePending: stageEvidence.committedCount,
            pendingCountWhilePending: stageEvidence.pendingCount,
            committedCountAfterHandoff: snapshot.committedCount,
            pendingCountAfterHandoff: snapshot.pendingCount
        )
    }
}

private struct PresentationParityStageEvidence {
    let pendingSurfaceExpected: Bool
    let pendingSurfaceMountedInWindow: Bool
    let outgoingFamily: PresentationParityFamily?
    let outgoingExactVisible: Bool
    let committedCount: Int
    let pendingCount: Int
}

enum PresentationParityIntegrationError: Error {
    case timeout(URL, String)
    case incomplete(PresentationParityFamily)
    case fixtureCreation(URL)
    case preparation(URL, String)
}

@MainActor
private extension ViewerModel {
    var presentationCounts: (committed: Int, pending: Int) {
        let committed = if case .presented = state { 1 } else { 0 }
        return (committed, pendingCandidate == nil ? 0 : 1)
    }

    var committedFamily: PresentationParityFamily? {
        guard case let .presented(_, presentation) = state else { return nil }
        return presentation.parityFamily
    }
}

@MainActor
private extension PreparedPresentation {
    var parityFamily: PresentationParityFamily {
        switch self {
        case .raster: .raster
        case .pdf: .pdf
        case .svg: .svg
        case .video: .video
        case .text: .text
        case .systemPreview: .systemPreview
        }
    }

    var nativeCanvasView: NSView? {
        switch self {
        case .raster: nil
        case let .pdf(controller): controller.canvasView
        case let .svg(controller): controller.canvasView
        case let .video(controller): controller.canvasView
        case let .text(controller): controller.canvasView
        case let .systemPreview(controller): controller.canvasView
        }
    }
}
