import AppKit
import OneView
import SwiftUI

struct DocumentPageRow: View {
    @Environment(\.displayScale) private var displayScale
    @State private var loaded: (id: PreviewID, image: CGImage)?
    @State private var isHovered = false
    let source: DocumentPageRailSource
    let index: Int
    let isSelected: Bool
    let layout: DocumentPageRailLayout
    let onSelect: () -> Void

    private var previewID: PreviewID {
        PreviewID(sourceID: source.previewIdentity, index: index, pixelSize: Int(220 * max(displayScale, 1)))
    }

    private var displayedThumbnail: CGImage? {
        if let loaded, loaded.id.sourceID == source.previewIdentity, loaded.id.index == index { return loaded.image }
        if case let .pdf(presentation, _) = source { return presentation.cachedThumbnail(at: index) }
        return nil
    }

    var body: some View {
        Button(action: onSelect) {
            HStack(alignment: .top, spacing: 6) {
                Text("\(index + 1)")
                    .font(.system(
                        size: layout.labelFontSize,
                        weight: isSelected ? .semibold : .regular
                    ).monospacedDigit())
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    .frame(width: layout.numberColumnWidth, alignment: .trailing)
                    .padding(.top, 3)

                thumbnailSurface
                    .frame(
                        width: layout.previewSize.width,
                        height: layout.previewSize.height,
                        alignment: .center
                    )
            }
            .padding(.vertical, layout.itemPadding)
            .padding(.leading, 4)
            .padding(.trailing, layout.itemPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                rowBackgroundColor,
                in: RoundedRectangle(cornerRadius: layout.itemCornerRadius, style: .continuous)
            )
            .contentShape(
                RoundedRectangle(cornerRadius: layout.itemCornerRadius, style: .continuous)
            )
            .animation(.easeOut(duration: 0.12), value: isHovered)
            .animation(.snappy(duration: 0.22, extraBounce: 0), value: isSelected)
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { isHovered = $0 }
        .accessibilityLabel(OneViewL10n.string(
            "viewer.page_position",
            Int64(index + 1),
            Int64(source.count)
        ))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .task(id: previewID) {
            let id = previewID
            guard loaded?.id != id,
                  let rendered = await loadThumbnail(pixelSize: id.pixelSize),
                  !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.14)) {
                loaded = (id, rendered)
            }
        }
    }

    private var rowBackgroundColor: Color {
        if isSelected { return Color.accentColor.opacity(0.13) }
        if isHovered { return Color.primary.opacity(0.055) }
        return .clear
    }

    @ViewBuilder
    private var thumbnailSurface: some View {
        let shape = RoundedRectangle(cornerRadius: layout.previewCornerRadius, style: .continuous)
        if let displayedThumbnail {
            Image(decorative: displayedThumbnail, scale: 1)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .background(source.isLightDocumentSurface ? Color.white : Color.clear)
                .clipShape(shape)
                .overlay {
                    shape.stroke(
                        isSelected ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.12),
                        lineWidth: isSelected ? 1 : 0.5
                    )
                }
                .shadow(color: .black.opacity(isHovered ? 0.13 : 0.08), radius: isHovered ? 3.5 : 2, y: 1)
                .transition(.opacity)
        } else {
            shape
                .fill(source.isLightDocumentSurface ? Color.white.opacity(0.72) : Color.primary.opacity(0.06))
                .overlay {
                    shape.stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
                }
        }
    }

    private func loadThumbnail(pixelSize: Int) async -> CGImage? {
        switch source {
        case let .pdf(presentation, _):
            await presentation.asyncThumbnail(at: index, maxPixelSize: pixelSize)
        case let .raster(asset, _, previews):
            await previews.image(for: asset, at: index, maxPixelSize: pixelSize)
        }
    }
}

private struct PreviewID: Hashable {
    let sourceID: DocumentPageRailSource.Identity
    let index: Int
    let pixelSize: Int
}
