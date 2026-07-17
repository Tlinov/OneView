import Foundation
import SwiftUI

struct ViewerBottomBar: View {
    @EnvironmentObject private var viewer: ViewerModel
    @EnvironmentObject private var controls: ViewerControls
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

            separator
            metadata

            if hasZoomControls {
                separator
                zoomControls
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

            separator
            Text(formatName)
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundStyle(.secondary)

            if hasZoomControls {
                separator
                zoomControls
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

            if hasZoomControls {
                separator
                zoomOutButton
                fitButton
                zoomInButton
            }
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
        case let .image(decoded) where decoded.frameCount > 1:
            MediaSequenceNavigator(
                selection: viewer.frameIndex,
                count: decoded.frameCount,
                isAnimated: decoded.isAnimated,
                isPlaying: viewer.isAnimationPlaying,
                compact: compact,
                select: viewer.showFrame,
                showPrevious: viewer.showPreviousFrame,
                showNext: viewer.showNextFrame,
                togglePlayback: viewer.togglePlayback
            )
        case let .video(playback):
            VideoTimelineNavigator(playback: playback, compact: compact)
        default:
            EmptyView()
        }
    }

    private var zoomControls: some View {
        HStack(spacing: 7) {
            zoomOutButton
            fitButton
            Button { controls.perform(.actualSize) } label: {
                Text("1:1")
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
            }
            .help("Исходный размер")
            zoomInButton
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

    private var zoomOutButton: some View {
        Button { controls.perform(.zoomOut) } label: {
            Image(systemName: "minus")
        }
        .accessibilityLabel("Уменьшить")
    }

    private var fitButton: some View {
        Button { controls.perform(.fit) } label: {
            Image(systemName: "arrow.down.right.and.arrow.up.left")
        }
        .help("Вместить")
        .accessibilityLabel("Вместить")
    }

    private var zoomInButton: some View {
        Button { controls.perform(.zoomIn) } label: {
            Image(systemName: "plus")
        }
        .accessibilityLabel("Увеличить")
    }

    private var separator: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.12))
            .frame(width: 1, height: 16)
            .padding(.horizontal, 3)
    }

    private var metadata: some View {
        HStack(spacing: 8) {
            switch content {
            case let .image(decoded):
                Text(decoded.formatName)
                Text("\(Int(decoded.sourcePixelSize.width)) × \(Int(decoded.sourcePixelSize.height))")
                if decoded.frameCount > 1 {
                    Text(decoded.isAnimated ? "Кадров: \(decoded.frameCount)" : "Страниц: \(decoded.frameCount)")
                }
            case let .video(playback):
                Text(formatName)
                Text("\(Int(playback.pixelSize.width)) × \(Int(playback.pixelSize.height))")
                Text(durationLabel(playback.duration))
            }

            if let size = asset.fileSize {
                Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
            }
        }
        .font(.system(size: 11, weight: .medium, design: .rounded))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 4)
    }

    private var positionLabel: String {
        guard let index = viewer.selectedIndex else { return "—" }
        return "\(index + 1)/\(viewer.catalog.count)"
    }

    private var hasInnerMediaNavigation: Bool {
        switch content {
        case let .image(decoded): decoded.frameCount > 1
        case .video: true
        }
    }

    private var hasZoomControls: Bool {
        if case .image = content { true } else { false }
    }

    private var formatName: String {
        switch content {
        case let .image(decoded): decoded.formatName
        case .video: asset.url.pathExtension.uppercased()
        }
    }

    private func durationLabel(_ duration: TimeInterval) -> String {
        let seconds = max(Int(duration.rounded()), 0)
        let minutes = seconds / 60
        return String(format: "%d:%02d", minutes, seconds % 60)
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
