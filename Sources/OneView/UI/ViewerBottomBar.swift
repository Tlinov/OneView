import SwiftUI

struct ViewerBottomBar: View {
    @EnvironmentObject private var viewer: ViewerModel
    @State private var showsDetails = false
    private var fileActions: MediaFileActionController {
        .shared
    }

    let asset: ImageAsset
    let presentation: PreparedPresentation?

    var body: some View {
        ViewThatFits(in: .horizontal) {
            controls(showFileName: true, innerNavigationIsCompact: false)
            controls(showFileName: true, innerNavigationIsCompact: true)
            controls(showFileName: false, innerNavigationIsCompact: true)
            minimalControls
        }
        .buttonStyle(ChromeIconButtonStyle())
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .glassEffect(.regular.interactive(), in: Capsule())
        .frame(maxWidth: .infinity)
    }

    private func controls(
        showFileName: Bool,
        innerNavigationIsCompact: Bool
    ) -> some View {
        HStack(spacing: 7) {
            if showFileName {
                fileName
                separator
            }
            navigationControls

            if hasInnerMediaNavigation {
                separator
                innerMediaNavigation(compact: innerNavigationIsCompact)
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

    private var fileName: some View {
        Button {
            fileActions.reveal(asset)
        } label: {
            fileNameLabel
                .frame(maxWidth: 220, alignment: .leading)
        }
        .buttonStyle(ChromeLabelButtonStyle())
        .contentShape(Capsule())
        .allowsWindowActivationEvents()
        .accessibilityLabel(OneViewL10n.string("viewer.reveal_file", asset.name))
        .accessibilityIdentifier("viewer.fileName")
        .help(OneViewL10n.string("menu.file.reveal"))
        .contextMenu {
            MediaFileContextMenu(
                asset: asset,
                actions: fileActions,
                showDetails: { showsDetails = true }
            )
        }
        .popover(isPresented: $showsDetails, arrowEdge: .bottom) {
            if let presentation {
                MediaDetailsPanel(asset: asset, presentation: presentation)
            }
        }
    }

    private var fileNameLabel: some View {
        HStack(spacing: 6) {
            Text(pendingAsset?.name ?? asset.name)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(pendingAsset == nil ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                .lineLimit(1)
                .truncationMode(.middle)
            if pendingAsset != nil {
                ProgressView()
                    .controlSize(.mini)
            }
        }
        .padding(.leading, 4)
        .padding(.trailing, 3)
        .frame(height: 26)
    }

    /// Медленный переход виден сразу: имя цели и спиннер приходят из pendingAsset,
    /// пока состояние ещё показывает предыдущий файл.
    private var pendingAsset: ImageAsset? {
        guard let pending = viewer.pendingAsset, pending.id != asset.id else { return nil }
        return pending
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
        switch (presentation, presentation?.capabilities.playback) {
        case let (.raster(raster)?, .discreteFrames(count)?):
            AnimatedFrameNavigator(
                animation: raster.playback,
                count: count,
                compact: compact,
                select: viewer.showFrame,
                showPrevious: viewer.showPreviousFrame,
                showNext: viewer.showNextFrame,
                togglePlayback: viewer.togglePlayback
            )
        case let (.svg(svg)?, .authored?):
            SVGPlaybackButton(presentation: svg, togglePlayback: viewer.togglePlayback)
        case let (.video(playback)?, .continuous?):
            VideoTimelineNavigator(playback: playback, compact: compact)
        default:
            EmptyView()
        }
    }

    private var previousButton: some View {
        Button(action: viewer.showPrevious) {
            Image(systemName: "chevron.left")
        }
        .disabled(!viewer.canShowPrevious)
        .accessibilityLabel(OneViewL10n.string("viewer.previous_file"))
    }

    private var nextButton: some View {
        Button(action: viewer.showNext) {
            Image(systemName: "chevron.right")
        }
        .disabled(!viewer.canShowNext)
        .accessibilityLabel(OneViewL10n.string("viewer.next_file"))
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
        presentation?.capabilities.playback != nil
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

private struct ChromeLabelButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.58 : 0.9)
    }
}
