import OneView
import SwiftUI

struct ViewerBottomBar: View {
    @EnvironmentObject private var viewer: ViewerModel
    @State private var availableWidth = ViewerBottomBarLayoutPolicy.namedFileMinimum

    let asset: ImageAsset
    let presentation: PreparedPresentation?

    var body: some View {
        Group {
            switch layoutMode {
            case .named:
                controls(showFileName: true)
            case .compact:
                controls(showFileName: false)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .glassEffect(.regular.interactive(), in: Capsule())
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { width in
            availableWidth = width
        }
    }

    private var layoutMode: ViewerBottomBarLayoutMode {
        ViewerBottomBarLayoutPolicy.mode(availableWidth: availableWidth)
    }

    private func controls(showFileName: Bool) -> some View {
        HStack(spacing: 7) {
            if showFileName {
                fileName
                separator
            }
            filePosition
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var fileName: some View {
        ViewerFileIdentityControl(
            asset: asset,
            presentation: presentation,
            appearance: .bottomBar
        )
    }

    private var filePosition: some View {
        Text(positionLabel)
            .font(.system(size: 11, weight: .medium, design: .rounded))
            .foregroundStyle(.secondary)
            .frame(minWidth: 34)
    }

    private var separator: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.12))
            .frame(width: 1, height: 16)
            .padding(.horizontal, 3)
    }

    private var positionLabel: String {
        Self.positionLabel(selectedIndex: viewer.selectedIndex, count: viewer.catalog.count)
    }

    static func positionLabel(selectedIndex: Int?, count: Int) -> String {
        guard let selectedIndex, selectedIndex >= 0, selectedIndex < count else { return "—" }
        return "\(selectedIndex + 1)/\(count)"
    }
}

enum ViewerBottomBarLayoutMode: Equatable {
    case named
    case compact
}

enum ViewerBottomBarLayoutPolicy {
    private static let outerPadding: CGFloat = 16
    private static let fileNameAllocation: CGFloat = 220
    private static let filePositionAllocation: CGFloat = 46

    static let namedFileMinimum = outerPadding
        + fileNameAllocation
        + filePositionAllocation

    static func mode(availableWidth: CGFloat) -> ViewerBottomBarLayoutMode {
        availableWidth >= namedFileMinimum ? .named : .compact
    }
}
