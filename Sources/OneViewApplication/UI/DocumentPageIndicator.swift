import SwiftUI

/// Subtle resting page-progress ticks along the left edge of multipage documents.
struct DocumentPageIndicator: View {
    let isLightDocumentSurface: Bool
    let layout: DocumentPageIndicatorLayout

    var body: some View {
        VStack(alignment: .leading, spacing: layout.tickSpacing) {
            ForEach(0 ..< layout.tickCount, id: \.self) { index in
                let isActive = index == layout.activeTickIndex
                Capsule(style: .continuous)
                    .fill(tickColor(isActive: isActive))
                    .frame(
                        width: isActive ? layout.activeWidth : layout.inactiveWidth,
                        height: isActive ? layout.activeHeight : layout.inactiveHeight
                    )
                    .shadow(
                        color: tickShadowColor(isActive: isActive),
                        radius: isActive ? 1.5 : 0.5
                    )
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 4)
        .animation(.easeOut(duration: 0.16), value: layout.activeTickIndex)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func tickColor(isActive: Bool) -> Color {
        if isLightDocumentSurface {
            return isActive ? Color.black.opacity(0.86) : Color.black.opacity(0.18)
        }
        return isActive ? Color.white.opacity(0.92) : Color.white.opacity(0.28)
    }

    private func tickShadowColor(isActive: Bool) -> Color {
        if isLightDocumentSurface {
            return Color.white.opacity(isActive ? 0.65 : 0.35)
        }
        return Color.black.opacity(isActive ? 0.50 : 0.25)
    }
}

struct DocumentPageIndicatorLayout: Equatable {
    static let minimumContainerWidth: CGFloat = 320
    static let minimumContainerHeight: CGFloat = 180
    static let maximumTickCount = 20

    let tickCount: Int
    let activeTickIndex: Int
    let tickSpacing: CGFloat = 7
    let inactiveWidth: CGFloat = 13
    let activeWidth: CGFloat = 22
    let inactiveHeight: CGFloat = 2.5
    let activeHeight: CGFloat = 3

    init?(containerSize: CGSize, pageCount: Int, currentPage: Int) {
        guard pageCount > 1,
              containerSize.width >= Self.minimumContainerWidth,
              containerSize.height >= Self.minimumContainerHeight
        else { return nil }

        let usableHeight = max(containerSize.height - 120, 60)
        let capacity = max(5, Int(usableHeight / 10))
        let tickCount = min(pageCount, Self.maximumTickCount, capacity)
        let clampedPage = min(max(currentPage, 0), pageCount - 1)
        let activeIndex: Int
        if tickCount == pageCount {
            activeIndex = clampedPage
        } else {
            let progress = Double(clampedPage) / Double(pageCount - 1)
            activeIndex = Int((progress * Double(tickCount - 1)).rounded())
        }

        self.tickCount = tickCount
        activeTickIndex = min(max(activeIndex, 0), tickCount - 1)
    }
}
