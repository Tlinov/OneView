import SwiftUI

struct DocumentPageRail: View {
    let asset: ImageAsset
    let selection: Int
    let count: Int
    let previews: DocumentPagePreviewProvider

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(spacing: 7) {
                    ForEach(0 ..< count, id: \.self) { index in
                        DocumentPageButton(
                            asset: asset,
                            index: index,
                            count: count,
                            isSelected: index == selection,
                            previews: previews
                        )
                        .id(index)
                    }
                }
                .padding(6)
            }
            .scrollIndicators(.hidden)
            .frame(width: 66)
            .frame(maxHeight: .infinity)
            .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 16))
            .overlay {
                RoundedRectangle(cornerRadius: 16)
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
        .accessibilityLabel("Страницы документа")
    }
}

private struct DocumentPageButton: View {
    @EnvironmentObject private var viewer: ViewerModel
    @State private var image: CGImage?
    let asset: ImageAsset
    let index: Int
    let count: Int
    let isSelected: Bool
    let previews: DocumentPagePreviewProvider

    var body: some View {
        Button {
            viewer.showFrame(at: index)
        } label: {
            DocumentPageThumbnail(
                image: image,
                number: index + 1,
                isSelected: isSelected
            )
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Страница \(index + 1) из \(count)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .task(id: PreviewID(assetID: asset.id, index: index)) {
            image = nil
            image = await previews.image(
                for: asset,
                at: index,
                maxPixelSize: 160
            )
        }
        .onDisappear {
            image = nil
        }
    }
}

private struct DocumentPageThumbnail: View {
    let image: CGImage?
    let number: Int
    let isSelected: Bool

    var body: some View {
        VStack(spacing: 3) {
            preview
                .frame(width: 46, height: 54)
                .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 6))
                .clipShape(RoundedRectangle(cornerRadius: 6))

            Text("\(number)")
                .font(.system(size: 9, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(isSelected ? .primary : .secondary)
                .frame(height: 11)
        }
        .padding(3)
        .background(Color.primary.opacity(isSelected ? 0.14 : 0), in: RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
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
