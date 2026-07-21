import SwiftUI

struct ViewerBottomBar: View {
    @EnvironmentObject private var viewer: ViewerModel
    let asset: ImageAsset
    let content: ViewerChromeContent

    var body: some View {
        ViewThatFits(in: .horizontal) {
            fullControls
            compactControls
            minimalControls
        }
        .buttonStyle(ChromeIconButtonStyle())
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .glassEffect(.regular.interactive(), in: Capsule())
        .frame(maxWidth: .infinity)
    }

    private var fullControls: some View {
        HStack(spacing: 7) {
            navigationControls

            if hasInnerMediaNavigation {
                separator
                innerMediaNavigation(compact: false)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var compactControls: some View {
        HStack(spacing: 7) {
            navigationControls

            if hasInnerMediaNavigation {
                separator
                innerMediaNavigation(compact: true)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var minimalControls: some View {
        HStack(spacing: 7) {
            if hasInnerMediaNavigation {
                innerMediaNavigation(compact: true)
                separator
            }

            previousButton
            nextButton
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var navigationControls: some View {
        HStack(spacing: 7) {
            previousButton

            Text(positionLabel)
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundStyle(.secondary)
                .frame(minWidth: 34)

            nextButton
        }
    }

    @ViewBuilder
    private func innerMediaNavigation(compact: Bool) -> some View {
        switch content {
        case let .image(decoded) where decoded.isAnimated:
            AnimatedFrameNavigator(
                selection: decoded.frameIndex,
                count: decoded.frameCount,
                isPlaying: viewer.isAnimationPlaying,
                compact: compact,
                select: viewer.showFrame,
                showPrevious: viewer.showPreviousFrame,
                showNext: viewer.showNextFrame,
                togglePlayback: viewer.togglePlayback
            )
        case let .video(playback):
            VideoTimelineNavigator(playback: playback, compact: compact)
        case .text:
            EmptyView()
        default:
            EmptyView()
        }
    }

    private var previousButton: some View {
        Button(action: viewer.showPrevious) {
            Image(systemName: "chevron.left")
        }
        .disabled(!viewer.canShowPrevious)
        .accessibilityLabel("Предыдущий файл")
    }

    private var nextButton: some View {
        Button(action: viewer.showNext) {
            Image(systemName: "chevron.right")
        }
        .disabled(!viewer.canShowNext)
        .accessibilityLabel("Следующий файл")
    }

    private var separator: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.12))
            .frame(width: 1, height: 16)
            .padding(.horizontal, 3)
    }

    private var positionLabel: String {
        Self.positionLabel(for: asset.id, in: viewer.catalog)
    }

    static func positionLabel(for assetID: URL, in catalog: [ImageAsset]) -> String {
        guard let index = catalog.firstIndex(where: { $0.id == assetID }) else { return "—" }
        return "\(index + 1)/\(catalog.count)"
    }

    private var hasInnerMediaNavigation: Bool {
        switch content {
        case let .image(decoded): decoded.isAnimated
        case .video: true
        case .text: false
        }
    }
}

private struct ChromeIconButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.primary)
            .opacity(isEnabled ? (configuration.isPressed ? 0.55 : 0.82) : 0.24)
            .frame(minWidth: 26, minHeight: 26)
            .contentShape(Rectangle())
    }
}
