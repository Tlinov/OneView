import SwiftUI

struct PDFLinkPreviewOverlay: View {
    @ObservedObject var controller: PDFLinkPreviewController
    let containerSize: CGSize
    let onNavigate: (PDFLinkPreviewItem) -> Void

    var body: some View {
        let canPresent = containerSize.width > 120 && containerSize.height > 120
        if let item = controller.activePreview, canPresent {
            let layout = CardPlacement(item: item, containerSize: containerSize)
            PDFLinkPreviewCard(
                item: item,
                cardSize: layout.size,
                onNavigate: { onNavigate(item) },
                onClose: { controller.dismiss() }
            )
            .position(layout.center)
            .onHover { inside in
                controller.setPointerInsideCard(inside)
            }
            .transition(.opacity.combined(with: .scale(scale: 0.97)))
        }
    }
}

private struct CardPlacement {
    let size: CGSize
    let center: CGPoint

    init(item: PDFLinkPreviewItem, containerSize: CGSize) {
        let horizontalMargin: CGFloat = 14
        let verticalMargin: CGFloat = 14
        let headerHeight: CGFloat = 28
        let padding: CGFloat = 12
        let maxCardWidth = min(max(containerSize.width - horizontalMargin * 2, 200), 540)
        let imageWidth = min(item.snippetPointSize.width, maxCardWidth - padding * 2)
        let aspect = max(item.snippetPointSize.height / max(item.snippetPointSize.width, 1), 0.15)
        let imageHeight = min(imageWidth * aspect, min(max(containerSize.height * 0.42, 110), 230))
        let cardWidth = imageWidth + padding * 2
        let cardHeight = imageHeight + headerHeight + padding * 1.5
        size = CGSize(width: cardWidth, height: cardHeight)

        let anchor = item.anchorRectInReader
        let desiredCenterX = anchor.midX
        let minCenterX = horizontalMargin + cardWidth * 0.5
        let maxCenterX = max(containerSize.width - horizontalMargin - cardWidth * 0.5, minCenterX)
        let clampedX = min(max(desiredCenterX, minCenterX), maxCenterX)

        let gap: CGFloat = 8
        let belowTop = anchor.maxY + gap
        let aboveBottom = anchor.minY - gap
        let fitsBelow = belowTop + cardHeight + verticalMargin <= containerSize.height
        let fitsAbove = aboveBottom - cardHeight >= verticalMargin

        let topY: CGFloat = if fitsBelow || !fitsAbove {
            min(max(belowTop, verticalMargin), max(containerSize.height - verticalMargin - cardHeight, verticalMargin))
        } else {
            max(aboveBottom - cardHeight, verticalMargin)
        }
        center = CGPoint(x: clampedX, y: topY + cardHeight * 0.5)
    }
}

private struct PDFLinkPreviewCard: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let item: PDFLinkPreviewItem
    let cardSize: CGSize
    let onNavigate: () -> Void
    let onClose: () -> Void

    private let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Button(action: onNavigate) {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.turn.down.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Text(headerLabel)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .monospacedDigit()
                    }
                }
                .buttonStyle(.plain)

                Spacer(minLength: 4)

                if item.isPinned {
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 18, height: 18)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 7)

            Button(action: onNavigate) {
                Image(decorative: item.snippetImage, scale: 2)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(Color.black.opacity(0.08), lineWidth: 0.5)
                    }
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 8)
            .padding(.bottom, 8)
        }
        .frame(width: cardSize.width, height: cardSize.height)
        .background { cardSurface }
        .overlay {
            shape
                .stroke(Color.primary.opacity(0.13), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(0.08), radius: 4, x: 0, y: 2)
        .shadow(color: .black.opacity(0.18), radius: 18, x: 0, y: 8)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("viewer.pdf.linkPreview")
    }

    private var headerLabel: String {
        let pageLabel = OneViewL10n.string("pdf.preview_go", Int64(item.targetPageIndex + 1))
        if let section = item.sectionTitle, !section.isEmpty {
            return "\(section) · \(pageLabel)"
        }
        return pageLabel
    }

    @ViewBuilder
    private var cardSurface: some View {
        if reduceTransparency {
            shape.fill(Color(nsColor: .windowBackgroundColor))
        } else {
            Color.clear.glassEffect(
                .regular.tint(Color(nsColor: .windowBackgroundColor).opacity(0.84)),
                in: shape
            )
        }
    }
}
