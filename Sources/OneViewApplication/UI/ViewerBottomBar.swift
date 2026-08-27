import OneView
import SwiftUI

struct ViewerBottomBar: View {
    @EnvironmentObject private var viewer: ViewerModel
    @State private var availableWidth = ViewerBottomBarLayoutPolicy.namedPlaybackMinimum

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
        .buttonStyle(ChromeIconButtonStyle())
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
        ViewerBottomBarLayoutPolicy.mode(
            availableWidth: availableWidth,
            hasInnerNavigation: hasInnerMediaNavigation
        )
    }

    private func controls(showFileName: Bool) -> some View {
        HStack(spacing: 7) {
            if showFileName {
                fileName
                separator
            }
            filePosition

            if hasInnerMediaNavigation {
                separator
                innerMediaNavigation
            }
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

    @ViewBuilder
    private var innerMediaNavigation: some View {
        switch (presentation, presentation?.capabilities.playback) {
        case let (.svg(svg)?, .authored?):
            SVGPlaybackButton(presentation: svg, togglePlayback: viewer.togglePlayback)
        default:
            EmptyView()
        }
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

    private var hasInnerMediaNavigation: Bool {
        Self.hasCustomPlaybackControls(presentation?.capabilities.playback)
    }

    static func hasCustomPlaybackControls(
        _ playback: PresentationPlaybackCapability?
    ) -> Bool {
        switch playback {
        case .authored?: true
        case .continuous?, .discreteFrames?, nil: false
        }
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
    private static let playbackAllocation: CGFloat = 46

    static let namedFileMinimum = outerPadding
        + fileNameAllocation
        + filePositionAllocation
    static let namedPlaybackMinimum = namedFileMinimum + playbackAllocation

    static func mode(
        availableWidth: CGFloat,
        hasInnerNavigation: Bool
    ) -> ViewerBottomBarLayoutMode {
        let namedMinimum = hasInnerNavigation ? namedPlaybackMinimum : namedFileMinimum
        return availableWidth >= namedMinimum ? .named : .compact
    }
}

private struct SVGPlaybackButton: View {
    @ObservedObject var presentation: SVGPresentationController
    let togglePlayback: () -> Void

    var body: some View {
        Button(action: togglePlayback) {
            Image(systemName: presentation.isPlaying ? "pause.fill" : "play.fill")
        }
        .accessibilityLabel(OneViewL10n.string(
            presentation.isPlaying ? "viewer.pause_animation" : "viewer.play_animation"
        ))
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
