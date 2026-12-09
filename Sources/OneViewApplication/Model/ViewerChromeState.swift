import Foundation
import OneView
import SwiftUI

enum ViewerChromeEdgeZone: Hashable {
    case top
    case bottom
    case leading
}

enum ViewerChromeHoldSource: Hashable {
    case fileMenu
    case detailsPopover
    case pdfNavigator
    case textSaveFailure
}

struct ViewerChromeState: Equatable {
    var isPinned = false
    var hoveredZones: Set<ViewerChromeEdgeZone> = []
    var activeTopHolds: Set<ViewerChromeHoldSource> = []
    var isNavigationHintVisible = false
    var isPlaybackScrubbing = false

    func showsTopHeader(for visibleFileState: ViewerModel.State) -> Bool {
        switch visibleFileState {
        case .empty:
            false
        case .failed:
            true
        case .presented:
            isPinned
                || !activeTopHolds.isEmpty
                || hoveredZones.contains(.top)
                || isNavigationHintVisible
        }
    }

    func showsWindowButtons(for visibleFileState: ViewerModel.State) -> Bool {
        switch visibleFileState {
        case .empty, .failed:
            true
        case .presented:
            isPinned
                || !activeTopHolds.isEmpty
                || hoveredZones.contains(.top)
        }
    }

    func showsBottomChrome(for visibleFileState: ViewerModel.State) -> Bool {
        guard case .presented = visibleFileState else { return false }
        return isPinned || isPlaybackScrubbing || hoveredZones.contains(.bottom)
    }

    @MainActor
    func hasLeadingPageRail(for visibleFileState: ViewerModel.State) -> Bool {
        guard case let .presented(_, presentation) = visibleFileState,
              let pagination = presentation.capabilities.pagination,
              pagination.count > 1
        else { return false }
        return true
    }

    @MainActor
    func showsLeadingChrome(for visibleFileState: ViewerModel.State) -> Bool {
        guard hasLeadingPageRail(for: visibleFileState) else { return false }
        return isPinned || hoveredZones.contains(.leading)
    }

    @MainActor
    func showsLeadingPageIndicator(for visibleFileState: ViewerModel.State) -> Bool {
        hasLeadingPageRail(for: visibleFileState) && !showsLeadingChrome(for: visibleFileState)
    }
}

extension ViewerModel {
    static let navigationHeaderHintDuration: Duration = .milliseconds(1200)

    var showsChrome: Bool {
        get { chromeState.isPinned }
        set { setChromePinned(newValue) }
    }

    var showsTopHeader: Bool {
        chromeState.showsTopHeader(for: visibleFileState)
    }

    var showsWindowButtons: Bool {
        chromeState.showsWindowButtons(for: visibleFileState)
    }

    var showsBottomChrome: Bool {
        chromeState.showsBottomChrome(for: visibleFileState)
    }

    var showsLeadingChrome: Bool {
        chromeState.showsLeadingChrome(for: visibleFileState)
    }

    var showsLeadingPageIndicator: Bool {
        chromeState.showsLeadingPageIndicator(for: visibleFileState)
    }

    var hasBottomPlaybackChrome: Bool {
        guard case let .presented(_, presentation) = visibleFileState else { return false }
        return ViewerPlaybackChromePolicy.placement(for: presentation.capabilities.playback) == .playbackOverlay
    }

    var hasLeadingPageRailChrome: Bool {
        chromeState.hasLeadingPageRail(for: visibleFileState)
    }

    func toggleChrome() {
        if !chromeState.isPinned, chromeState.isNavigationHintVisible {
            dismissNavigationHeaderHint()
            return
        }
        let nextPinned = !chromeState.isPinned
        var updated = chromeState
        updated.isPinned = nextPinned
        updated.isNavigationHintVisible = false
        navigationHeaderHintTask?.cancel()
        navigationHeaderHintTask = nil
        if !nextPinned {
            updated.hoveredZones = []
        }
        chromeState = updated
        if !nextPinned {
            chromeHoverDidSuppress?()
        }
    }

    func setChromePinned(_ pinned: Bool) {
        guard chromeState.isPinned != pinned else { return }
        var updated = chromeState
        updated.isPinned = pinned
        if pinned {
            updated.isNavigationHintVisible = false
            navigationHeaderHintTask?.cancel()
            navigationHeaderHintTask = nil
        }
        chromeState = updated
    }

    func setHoveredChromeZones(_ zones: Set<ViewerChromeEdgeZone>) {
        guard chromeState.hoveredZones != zones else { return }
        chromeState.hoveredZones = zones
    }

    func setTopChromeHold(_ source: ViewerChromeHoldSource, active: Bool) {
        var updated = chromeState
        if active {
            updated.activeTopHolds.insert(source)
        } else {
            updated.activeTopHolds.remove(source)
        }
        guard chromeState != updated else { return }
        chromeState = updated
    }

    func setPlaybackScrubbing(_ isScrubbing: Bool) {
        guard chromeState.isPlaybackScrubbing != isScrubbing else { return }
        chromeState.isPlaybackScrubbing = isScrubbing
    }

    func flashNavigationHeaderHint(duration: Duration = ViewerModel.navigationHeaderHintDuration) {
        guard !chromeState.isPinned else { return }
        navigationHeaderHintTask?.cancel()
        if !chromeState.isNavigationHintVisible {
            chromeState.isNavigationHintVisible = true
        }
        navigationHeaderHintTask = Task { [weak self] in
            do {
                try await Task.sleep(for: duration)
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            chromeState.isNavigationHintVisible = false
            navigationHeaderHintTask = nil
        }
    }

    func dismissNavigationHeaderHint() {
        navigationHeaderHintTask?.cancel()
        navigationHeaderHintTask = nil
        if chromeState.isNavigationHintVisible {
            chromeState.isNavigationHintVisible = false
        }
    }

    func consumePendingNavigationHeaderHintIfNeeded() {
        guard pendingNavigationHeaderHint else { return }
        pendingNavigationHeaderHint = false
        guard case .presented = visibleFileState else { return }
        flashNavigationHeaderHint()
    }
}

struct PDFNavigatorChromeHold: View {
    @EnvironmentObject private var viewer: ViewerModel
    @ObservedObject var presentation: PDFPresentationController

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onAppear {
                viewer.setTopChromeHold(.pdfNavigator, active: presentation.showsNavigator)
            }
            .onChange(of: presentation.showsNavigator) { _, isPresented in
                viewer.setTopChromeHold(.pdfNavigator, active: isPresented)
            }
            .onDisappear {
                viewer.setTopChromeHold(.pdfNavigator, active: false)
            }
    }
}
