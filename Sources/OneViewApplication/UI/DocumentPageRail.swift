import AppKit
import OneView
import SwiftUI

enum DocumentPageCountFormatter {
    static func localizationKey(for count: Int) -> String {
        let absCount = abs(count)
        if absCount == 1 { return "viewer.page_count.one" }
        let mod100 = absCount % 100
        let mod10 = absCount % 10
        if mod100 >= 11, mod100 <= 14 {
            return "viewer.page_count.many"
        }
        switch mod10 {
        case 1:
            return "viewer.page_count.one_compound"
        case 2 ... 4:
            return "viewer.page_count.few"
        default:
            return "viewer.page_count.many"
        }
    }

    static func string(count: Int) -> String {
        OneViewL10n.string(localizationKey(for: count), Int64(count))
    }
}

@MainActor
enum DocumentPageRailSource {
    case pdf(PDFPresentationController)
    case raster(asset: ImageAsset, count: Int, previews: DocumentPagePreviewProvider)

    var count: Int {
        switch self {
        case let .pdf(presentation):
            presentation.pageCount
        case let .raster(_, count, _):
            count
        }
    }

    var isLightDocumentSurface: Bool {
        if case .pdf = self { return true }
        return false
    }

    var previewIdentity: String {
        switch self {
        case let .pdf(presentation):
            "pdf:\(ObjectIdentifier(presentation))"
        case let .raster(asset, _, _):
            "raster:\(asset.id.absoluteString)"
        }
    }
}

struct DocumentPageRail: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let source: DocumentPageRailSource
    let selection: Int
    let layout: DocumentPageRailLayout
    var isVisible = true
    let onSelectPage: (Int) -> Void

    @State private var scrollPosition = ScrollPosition(edge: .top)
    @State private var scrollMetrics = MinimalScrollMetrics.empty

    private var showsHeaderDivider: Bool {
        scrollMetrics.contentOffsetY > 2
    }

    private var showsBottomScrollFade: Bool {
        scrollMetrics.isScrollable
            && (scrollMetrics.maximumScrollOffset - scrollMetrics.contentOffsetY) > 2
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: layout.itemSpacing) {
                        ForEach(0 ..< source.count, id: \.self) { index in
                            DocumentPageRow(
                                source: source,
                                index: index,
                                isSelected: index == selection,
                                layout: layout,
                                onSelect: { onSelectPage(index) }
                            )
                            .id(index)
                        }
                    }
                    .padding(.leading, layout.railPadding)
                    .padding(.trailing, layout.railPadding + 8)
                    .padding(.top, 2)
                    .padding(.bottom, layout.railPadding)
                }
                .scrollIndicators(.never)
                .scrollPosition($scrollPosition)
                .onScrollGeometryChange(for: MinimalScrollMetrics.self) { geometry in
                    MinimalScrollMetrics(
                        contentOffsetY: geometry.contentOffset.y + geometry.contentInsets.top,
                        contentHeight: geometry.contentSize.height,
                        visibleHeight: geometry.visibleRect.height
                    )
                } action: { _, updated in
                    scrollMetrics = updated
                }
                .mask { scrollEdgeFadeMask }
                .overlay(alignment: .trailing) {
                    MinimalVerticalScrollbar(
                        metrics: scrollMetrics,
                        tone: .adaptive,
                        onScrollToOffset: { offsetY in
                            scrollPosition.scrollTo(y: offsetY)
                        }
                    )
                }
                .onAppear { proxy.scrollTo(selection, anchor: .center) }
                .onChange(of: selection) { _, value in
                    if isVisible {
                        withAnimation(.snappy(duration: 0.24, extraBounce: 0)) {
                            proxy.scrollTo(value, anchor: .center)
                        }
                    } else {
                        proxy.scrollTo(value, anchor: .center)
                    }
                }
            }
        }
        .frame(width: layout.railWidth, height: layout.railHeight)
        .background { railSurface }
        .overlay {
            RoundedRectangle(cornerRadius: layout.railCornerRadius, style: .continuous)
                .stroke(Color.primary.opacity(0.11), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
        .contentShape(RoundedRectangle(cornerRadius: layout.railCornerRadius, style: .continuous))
        .pointerStyle(.default)
        .shadow(color: .black.opacity(0.06), radius: 3, x: 0, y: 1)
        .shadow(color: .black.opacity(0.14), radius: 18, x: 0, y: 8)
        .allowsWindowActivationEvents()
        .focusEffectDisabled()
        .accessibilityLabel(OneViewL10n.string("viewer.pages"))
        .accessibilityIdentifier("viewer.pages.drawer")
    }

    @ViewBuilder
    private var railSurface: some View {
        let shape = RoundedRectangle(cornerRadius: layout.railCornerRadius, style: .continuous)
        if reduceTransparency {
            shape.fill(Color(nsColor: .windowBackgroundColor))
        } else {
            Color.clear.glassEffect(
                .regular.tint(Color(nsColor: .windowBackgroundColor).opacity(0.76)),
                in: shape
            )
        }
    }

    private var header: some View {
        HStack {
            Text(DocumentPageCountFormatter.string(count: source.count))
                .font(.system(size: layout.headerFontSize, weight: .medium).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .frame(height: layout.headerHeight)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(height: 0.5)
                .opacity(showsHeaderDivider ? 1 : 0)
                .animation(.easeOut(duration: 0.14), value: showsHeaderDivider)
        }
    }

    private var scrollEdgeFadeMask: some View {
        VStack(spacing: 0) {
            LinearGradient(
                colors: [showsHeaderDivider ? .clear : .black, .black],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 10)
            Color.black
            LinearGradient(
                colors: [.black, showsBottomScrollFade ? .clear : .black],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 18)
        }
    }
}

private struct DocumentPageRow: View {
    @Environment(\.displayScale) private var displayScale
    @State private var thumbnail: PageThumbnailImage?
    @State private var loadedPreviewID: PreviewID?
    @State private var isHovered = false
    let source: DocumentPageRailSource
    let index: Int
    let isSelected: Bool
    let layout: DocumentPageRailLayout
    let onSelect: () -> Void

    private var displayedThumbnail: PageThumbnailImage? {
        thumbnail ?? cachedThumbnail()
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
        .task(id: PreviewID(sourceID: source.previewIdentity, index: index)) {
            let previewID = PreviewID(sourceID: source.previewIdentity, index: index)
            if loadedPreviewID != previewID {
                thumbnail = cachedThumbnail()
            }
            if thumbnail != nil {
                loadedPreviewID = previewID
                return
            }
            let rendered = await loadThumbnail()
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.14)) {
                thumbnail = rendered
            }
            loadedPreviewID = previewID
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
            displayedThumbnail.image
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

    private func cachedThumbnail() -> PageThumbnailImage? {
        switch source {
        case let .pdf(presentation):
            presentation.cachedThumbnail(at: index).map(PageThumbnailImage.nsImage)
        case .raster:
            nil
        }
    }

    private func loadThumbnail() async -> PageThumbnailImage? {
        let pixelSize = Int(220 * max(displayScale, 1))
        return switch source {
        case let .pdf(presentation):
            await presentation.asyncThumbnail(at: index, maxPixelSize: pixelSize)
                .map(PageThumbnailImage.nsImage)
        case let .raster(asset, _, previews):
            await previews.image(
                for: asset,
                at: index,
                maxPixelSize: pixelSize
            ).map(PageThumbnailImage.cgImage)
        }
    }
}

private enum PageThumbnailImage {
    case nsImage(NSImage)
    case cgImage(CGImage)

    var image: Image {
        switch self {
        case let .nsImage(nsImage):
            Image(nsImage: nsImage)
        case let .cgImage(cgImage):
            Image(decorative: cgImage, scale: 1)
        }
    }
}

private struct PreviewID: Hashable {
    let sourceID: String
    let index: Int
}

struct DocumentPageRailLayout: Equatable {
    static let topClearance: CGFloat = 44
    static let bottomClearance: CGFloat = 14
    static let minimumContainerWidth: CGFloat = 440
    static let minimumRailHeight: CGFloat = 140

    let railWidth: CGFloat
    let railHeight: CGFloat
    let headerHeight: CGFloat
    let headerFontSize: CGFloat
    let railPadding: CGFloat
    let railCornerRadius: CGFloat
    let itemSpacing: CGFloat
    let itemPadding: CGFloat
    let itemCornerRadius: CGFloat
    let numberColumnWidth: CGFloat
    let previewSize: CGSize
    let previewCornerRadius: CGFloat
    let labelFontSize: CGFloat

    init?(containerSize: CGSize, pageCount: Int) {
        let availableHeight = containerSize.height - Self.topClearance - Self.bottomClearance
        guard pageCount > 1,
              containerSize.width >= Self.minimumContainerWidth,
              availableHeight >= Self.minimumRailHeight
        else { return nil }

        let scale = min(max(containerSize.width / 760, 0.80), 1)
        railWidth = (180 * scale).rounded()
        headerHeight = (36 * scale).rounded()
        headerFontSize = max((12 * scale).rounded(), 11)
        railPadding = (8 * scale).rounded()
        railCornerRadius = (16 * scale).rounded()
        itemSpacing = (6 * scale).rounded()
        itemPadding = (7 * scale).rounded()
        itemCornerRadius = (11 * scale).rounded()
        numberColumnWidth = (22 * scale).rounded()
        previewSize = CGSize(
            width: (108 * scale).rounded(),
            height: (144 * scale).rounded()
        )
        previewCornerRadius = (5 * scale).rounded()
        labelFontSize = max((11 * scale).rounded(), 10)

        let itemHeight = previewSize.height + 2 * itemPadding
        let contentHeight = headerHeight
            + 2
            + railPadding
            + CGFloat(pageCount) * itemHeight
            + CGFloat(max(pageCount - 1, 0)) * itemSpacing
        railHeight = min(contentHeight, availableHeight)
    }
}
