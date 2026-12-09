import SwiftUI

package struct MinimalScrollMetrics: Equatable {
    package static let empty = Self(contentOffsetY: 0, contentHeight: 0, visibleHeight: 0)

    package let contentOffsetY: CGFloat
    package let contentHeight: CGFloat
    package let visibleHeight: CGFloat

    package init(
        contentOffsetY: CGFloat,
        contentHeight: CGFloat,
        visibleHeight: CGFloat
    ) {
        self.contentOffsetY = contentOffsetY
        self.contentHeight = contentHeight
        self.visibleHeight = visibleHeight
    }

    package var isScrollable: Bool {
        contentHeight > visibleHeight + 1 && visibleHeight > 0
    }

    package var maximumScrollOffset: CGFloat {
        max(contentHeight - visibleHeight, 0)
    }

    package func thumbFrame(
        trackHeight: CGFloat,
        minimumThumbHeight: CGFloat = 28
    ) -> (height: CGFloat, offsetY: CGFloat)? {
        guard isScrollable, trackHeight > 0 else { return nil }
        let ratio = visibleHeight / contentHeight
        let thumbHeight = min(trackHeight, max(minimumThumbHeight, trackHeight * ratio))
        let maxOffset = max(maximumScrollOffset, 1)
        let progress = min(max(contentOffsetY / maxOffset, 0), 1)
        let maxTravel = max(trackHeight - thumbHeight, 0)
        return (height: thumbHeight, offsetY: progress * maxTravel)
    }

    package func isApproximatelyEqual(to other: Self, tolerance: CGFloat = 0.25) -> Bool {
        abs(contentOffsetY - other.contentOffsetY) <= tolerance
            && abs(contentHeight - other.contentHeight) <= tolerance
            && abs(visibleHeight - other.visibleHeight) <= tolerance
    }
}

/// Isolated scroll-indicator state observed only by `ObservedDocumentScrollbar`
/// so 120 Hz document scrolling never re-evaluates parent reader views.
@MainActor
package final class DocumentScrollIndicatorModel: ObservableObject {
    @Published package private(set) var metrics = MinimalScrollMetrics.empty
    @Published package private(set) var isScrollingActive = false

    private let fadeDelay: Duration
    private var fadeDeadline: ContinuousClock.Instant?
    private var fadeTask: Task<Void, Never>?

    package init(fadeDelay: Duration = .milliseconds(1100)) {
        self.fadeDelay = fadeDelay
    }

    package func update(_ next: MinimalScrollMetrics, userScrolled: Bool) {
        if !metrics.isApproximatelyEqual(to: next) {
            metrics = next
        }
        guard next.isScrollable else {
            cancelFade()
            if isScrollingActive { isScrollingActive = false }
            return
        }
        guard userScrolled else { return }
        if !isScrollingActive { isScrollingActive = true }
        scheduleFade()
    }

    package func reset() {
        cancelFade()
        if metrics != .empty { metrics = .empty }
        if isScrollingActive { isScrollingActive = false }
    }

    package func invalidate() {
        reset()
    }

    private func scheduleFade() {
        fadeDeadline = ContinuousClock.now.advanced(by: fadeDelay)
        guard fadeTask == nil else { return }
        fadeTask = Task { @MainActor [weak self] in
            while let self, let deadline = fadeDeadline {
                if ContinuousClock.now >= deadline { break }
                do {
                    try await Task.sleep(until: deadline, clock: .continuous)
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
            }
            guard let self, !Task.isCancelled else { return }
            fadeDeadline = nil
            fadeTask = nil
            isScrollingActive = false
        }
    }

    private func cancelFade() {
        fadeDeadline = nil
        fadeTask?.cancel()
        fadeTask = nil
    }
}

package enum MinimalScrollbarTone {
    case adaptive
    case lightDocument
    case darkDocument

    func fillColor(isHovered: Bool, isDragging: Bool) -> Color {
        switch self {
        case .adaptive:
            if isDragging { return Color.primary.opacity(0.42) }
            if isHovered { return Color.primary.opacity(0.30) }
            return Color.primary.opacity(0.16)
        case .lightDocument:
            if isDragging { return Color.black.opacity(0.50) }
            if isHovered { return Color.black.opacity(0.36) }
            return Color.black.opacity(0.22)
        case .darkDocument:
            if isDragging { return Color.white.opacity(0.54) }
            if isHovered { return Color.white.opacity(0.38) }
            return Color.white.opacity(0.24)
        }
    }

    var haloColor: Color {
        switch self {
        case .adaptive:
            .clear
        case .lightDocument:
            Color.white.opacity(0.55)
        case .darkDocument:
            Color.black.opacity(0.40)
        }
    }
}

package struct ObservedDocumentScrollbar: View {
    @ObservedObject var indicator: DocumentScrollIndicatorModel
    let tone: MinimalScrollbarTone
    let topInset: CGFloat
    let bottomInset: CGFloat
    let trailingInset: CGFloat
    let onScrollToOffset: (CGFloat) -> Void

    package init(
        indicator: DocumentScrollIndicatorModel,
        tone: MinimalScrollbarTone,
        topInset: CGFloat = 14,
        bottomInset: CGFloat = 14,
        trailingInset: CGFloat = 5,
        onScrollToOffset: @escaping (CGFloat) -> Void
    ) {
        self.indicator = indicator
        self.tone = tone
        self.topInset = topInset
        self.bottomInset = bottomInset
        self.trailingInset = trailingInset
        self.onScrollToOffset = onScrollToOffset
    }

    package var body: some View {
        MinimalVerticalScrollbar(
            metrics: indicator.metrics,
            tone: tone,
            autoHides: true,
            isScrollActivityVisible: indicator.isScrollingActive,
            topInset: topInset,
            bottomInset: bottomInset,
            trailingInset: trailingInset,
            onScrollToOffset: onScrollToOffset
        )
    }
}

package struct MinimalVerticalScrollbar: View {
    let metrics: MinimalScrollMetrics
    let tone: MinimalScrollbarTone
    let autoHides: Bool
    let isScrollActivityVisible: Bool
    let topInset: CGFloat
    let bottomInset: CGFloat
    let trailingInset: CGFloat
    let onScrollToOffset: (CGFloat) -> Void

    @State private var isHovered = false
    @State private var dragStartOffset: CGFloat?

    package init(
        metrics: MinimalScrollMetrics,
        tone: MinimalScrollbarTone,
        autoHides: Bool = false,
        isScrollActivityVisible: Bool = true,
        topInset: CGFloat = 6,
        bottomInset: CGFloat = 6,
        trailingInset: CGFloat = 5,
        onScrollToOffset: @escaping (CGFloat) -> Void
    ) {
        self.metrics = metrics
        self.tone = tone
        self.autoHides = autoHides
        self.isScrollActivityVisible = isScrollActivityVisible
        self.topInset = topInset
        self.bottomInset = bottomInset
        self.trailingInset = trailingInset
        self.onScrollToOffset = onScrollToOffset
    }

    private var isInteractive: Bool {
        isHovered || dragStartOffset != nil
    }

    private var isThumbVisible: Bool {
        !autoHides || isScrollActivityVisible || isInteractive
    }

    package var body: some View {
        GeometryReader { geometry in
            let trackHeight = max(geometry.size.height - topInset - bottomInset, 0)
            if let thumb = metrics.thumbFrame(trackHeight: trackHeight) {
                ZStack(alignment: .topTrailing) {
                    Color.clear
                    Capsule(style: .continuous)
                        .fill(tone.fillColor(isHovered: isHovered, isDragging: dragStartOffset != nil))
                        .frame(width: isInteractive ? 5 : 3.5, height: thumb.height)
                        .shadow(color: tone.haloColor, radius: 1)
                        .padding(.trailing, trailingInset)
                        .offset(y: topInset + thumb.offsetY)
                        .opacity(isThumbVisible ? 1 : 0)
                        .animation(.easeOut(duration: 0.14), value: isInteractive)
                        .animation(
                            .easeOut(duration: isThumbVisible ? 0.12 : 0.32),
                            value: isThumbVisible
                        )
                }
                .contentShape(Rectangle())
                .onHover { isHovered = $0 }
                .gesture(scrubGesture(trackHeight: trackHeight, thumb: thumb))
            }
        }
        .frame(width: 16)
    }

    private func scrubGesture(
        trackHeight: CGFloat,
        thumb: (height: CGFloat, offsetY: CGFloat)
    ) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let maxTravel = max(trackHeight - thumb.height, 0)
                let maxOffset = metrics.maximumScrollOffset
                guard maxTravel > 0, maxOffset > 0 else { return }

                let baseOffset: CGFloat
                if let existing = dragStartOffset {
                    baseOffset = existing
                } else {
                    let localStartY = value.startLocation.y - topInset
                    let thumbRange = thumb.offsetY ... (thumb.offsetY + thumb.height)
                    if thumbRange.contains(localStartY) {
                        baseOffset = metrics.contentOffsetY
                    } else {
                        let targetTop = min(max(localStartY - thumb.height / 2, 0), maxTravel)
                        baseOffset = (targetTop / maxTravel) * maxOffset
                    }
                    dragStartOffset = baseOffset
                }

                let deltaOffset = (value.translation.height / maxTravel) * maxOffset
                let targetOffset = min(max(baseOffset + deltaOffset, 0), maxOffset)
                onScrollToOffset(targetOffset)
            }
            .onEnded { _ in
                dragStartOffset = nil
            }
    }
}
