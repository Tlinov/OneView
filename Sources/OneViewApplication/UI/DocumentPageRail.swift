import OneView
import SwiftUI

struct DocumentPageRail: View {
    let asset: ImageAsset
    let selection: Int
    let count: Int
    let previews: DocumentPagePreviewProvider
    let layout: DocumentPageRailLayout

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(spacing: layout.itemSpacing) {
                    ForEach(0 ..< count, id: \.self) { index in
                        DocumentPageButton(
                            asset: asset,
                            index: index,
                            count: count,
                            isSelected: index == selection,
                            previews: previews,
                            layout: layout
                        )
                        .id(index)
                    }
                }
                .padding(layout.railPadding)
            }
            .scrollIndicators(.hidden)
            .frame(width: layout.railWidth, height: layout.railHeight)
            .glassEffect(
                .regular.interactive(),
                in: RoundedRectangle(cornerRadius: layout.railCornerRadius)
            )
            .overlay {
                RoundedRectangle(cornerRadius: layout.railCornerRadius)
                    .stroke(Color.primary.opacity(0.08), lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .onAppear { proxy.scrollTo(selection, anchor: .center) }
            .onChange(of: selection) { _, value in
                withAnimation(.easeOut(duration: 0.16)) {
                    proxy.scrollTo(value, anchor: .center)
                }
            }
        }
        .allowsWindowActivationEvents()
        .accessibilityLabel(OneViewL10n.string("viewer.pages"))
    }
}

private struct DocumentPageButton: View {
    @EnvironmentObject private var viewer: ViewerModel
    @Environment(\.displayScale) private var displayScale
    @State private var image: CGImage?
    let asset: ImageAsset
    let index: Int
    let count: Int
    let isSelected: Bool
    let previews: DocumentPagePreviewProvider
    let layout: DocumentPageRailLayout

    var body: some View {
        Button {
            viewer.showFrame(at: index)
        } label: {
            DocumentPageThumbnail(
                image: image,
                number: index + 1,
                isSelected: isSelected,
                layout: layout
            )
            .contentShape(RoundedRectangle(cornerRadius: layout.itemCornerRadius))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(OneViewL10n.string(
            "viewer.page_position",
            Int64(index + 1),
            Int64(count)
        ))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .task(id: PreviewID(assetID: asset.id, index: index)) {
            image = nil
            image = await previews.image(
                for: asset,
                at: index,
                maxPixelSize: Int(160 * max(displayScale, 1))
            )
        }
    }
}

private struct DocumentPageThumbnail: View {
    let image: CGImage?
    let number: Int
    let isSelected: Bool
    let layout: DocumentPageRailLayout

    var body: some View {
        VStack(spacing: layout.labelSpacing) {
            preview
                .frame(width: layout.previewSize.width, height: layout.previewSize.height)
                .background(
                    Color.primary.opacity(0.055),
                    in: RoundedRectangle(cornerRadius: layout.previewCornerRadius)
                )
                .clipShape(RoundedRectangle(cornerRadius: layout.previewCornerRadius))

            Text("\(number)")
                .font(.system(
                    size: layout.labelFontSize,
                    weight: .semibold,
                    design: .rounded
                ).monospacedDigit())
                .foregroundStyle(isSelected ? .primary : .secondary)
                .frame(height: layout.labelHeight)
        }
        .padding(layout.itemPadding)
        .background(
            Color.primary.opacity(isSelected ? 0.14 : 0),
            in: RoundedRectangle(cornerRadius: layout.itemCornerRadius)
        )
        .overlay {
            RoundedRectangle(cornerRadius: layout.itemCornerRadius)
                .stroke(Color.primary.opacity(isSelected ? 0.34 : 0.08), lineWidth: 1)
        }
    }

    @ViewBuilder
    private var preview: some View {
        if let image {
            Image(decorative: image, scale: 1)
                .resizable()
                .aspectRatio(contentMode: .fit)
        }
    }
}

private struct PreviewID: Hashable {
    let assetID: URL
    let index: Int
}

struct DocumentPageRailLayout: Equatable {
    static let topClearance: CGFloat = 52
    static let bottomClearance: CGFloat = 58
    static let minimumContainerWidth: CGFloat = 500
    static let minimumRailHeight: CGFloat = 120

    let railWidth: CGFloat
    let railHeight: CGFloat
    let railPadding: CGFloat
    let railCornerRadius: CGFloat
    let itemSpacing: CGFloat
    let itemPadding: CGFloat
    let itemCornerRadius: CGFloat
    let previewSize: CGSize
    let previewCornerRadius: CGFloat
    let labelSpacing: CGFloat
    let labelHeight: CGFloat
    let labelFontSize: CGFloat

    init?(containerSize: CGSize, pageCount: Int) {
        let availableHeight = containerSize.height - Self.topClearance - Self.bottomClearance
        guard pageCount > 0,
              containerSize.width >= Self.minimumContainerWidth,
              availableHeight >= Self.minimumRailHeight
        else { return nil }

        let scale = min(max(containerSize.width / 760, 0.72), 1)
        railWidth = 66 * scale
        railPadding = 6 * scale
        railCornerRadius = 16 * scale
        itemSpacing = 7 * scale
        itemPadding = 3 * scale
        itemCornerRadius = 10 * scale
        previewSize = CGSize(width: 46 * scale, height: 54 * scale)
        previewCornerRadius = 6 * scale
        labelSpacing = 3 * scale
        labelHeight = 11 * scale
        labelFontSize = 9 * scale

        let itemHeight = previewSize.height + labelSpacing + labelHeight + 2 * itemPadding
        let contentHeight = 2 * railPadding
            + CGFloat(pageCount) * itemHeight
            + CGFloat(max(pageCount - 1, 0)) * itemSpacing
        railHeight = min(contentHeight, availableHeight)
    }
}
