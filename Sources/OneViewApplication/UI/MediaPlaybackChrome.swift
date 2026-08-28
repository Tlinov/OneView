import OneView
import SwiftUI

struct MediaPlaybackChrome<Controls: View>: View {
    let asset: ImageAsset
    let presentation: PreparedPresentation
    private let controls: Controls

    init(
        asset: ImageAsset,
        presentation: PreparedPresentation,
        @ViewBuilder controls: () -> Controls
    ) {
        self.asset = asset
        self.presentation = presentation
        self.controls = controls()
    }

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                ViewerCenteredFileTitle(asset: asset, presentation: presentation)
                Spacer(minLength: 0)
            }

            VStack(spacing: 0) {
                Spacer(minLength: 0)
                controls
                    .padding(.horizontal, 18)
                    .padding(.bottom, 14)
            }
        }
        .environment(\.colorScheme, .dark)
    }
}

extension MediaPlaybackChrome where Controls == EmptyView {
    init(asset: ImageAsset, presentation: PreparedPresentation) {
        self.init(asset: asset, presentation: presentation) {
            EmptyView()
        }
    }
}

struct AnimatedRasterViewerChrome: View {
    let asset: ImageAsset
    let presentation: RasterPresentation
    let select: (Int) -> Void
    let togglePlayback: () -> Void

    var body: some View {
        MediaPlaybackChrome(asset: asset, presentation: .raster(presentation)) {
            AnimatedFrameNavigator(
                animation: presentation.playback,
                count: presentation.container.frameCount,
                select: select,
                togglePlayback: togglePlayback
            )
        }
    }
}

struct AuthoredSVGViewerChrome: View {
    let asset: ImageAsset
    @ObservedObject var presentation: SVGPresentationController
    let togglePlayback: () -> Void

    var body: some View {
        MediaPlaybackChrome(asset: asset, presentation: .svg(presentation)) {
            PlaybackControlCapsule {
                PlaybackToggleButton(
                    isPlaying: presentation.isPlaying,
                    action: togglePlayback,
                    accessibilityLabel: OneViewL10n.string(
                        presentation.isPlaying
                            ? "viewer.pause_animation"
                            : "viewer.play_animation"
                    )
                )
            }
        }
    }
}

struct AnimatedFrameNavigator: View {
    @ObservedObject var animation: AnimationPlayback
    let count: Int
    let select: (Int) -> Void
    let togglePlayback: () -> Void

    @State private var scrubPosition: Double?

    private var selection: Int {
        animation.targetFrameIndex
    }

    private var isPlaying: Bool {
        animation.isPlaying
    }

    var body: some View {
        PlaybackControlCapsule(maxWidth: 620) {
            HStack(spacing: 12) {
                PlaybackToggleButton(
                    isPlaying: isPlaying,
                    action: togglePlayback,
                    accessibilityLabel: OneViewL10n.string(
                        isPlaying ? "viewer.pause" : "viewer.play"
                    )
                )

                Slider(
                    value: Binding(
                        get: { scrubPosition ?? Double(selection) },
                        set: { scrubPosition = $0 }
                    ),
                    in: 0 ... Double(max(count - 1, 1)),
                    step: 1,
                    onEditingChanged: { editing in
                        if editing {
                            if isPlaying { togglePlayback() }
                        } else if let scrubPosition {
                            self.scrubPosition = nil
                            select(Int(scrubPosition.rounded()))
                        }
                    }
                )
                .controlSize(.regular)
                .tint(.white.opacity(0.92))
                .frame(minWidth: 160)
                .accessibilityLabel(OneViewL10n.string("viewer.frame"))
                .accessibilityValue(OneViewL10n.string(
                    "viewer.position_of",
                    Int64(displayedFrame + 1),
                    Int64(count)
                ))
                .accessibilityIdentifier("viewer.playback.position")

                Text("\(displayedFrame + 1)/\(count)")
                    .font(.system(size: 11, weight: .medium, design: .rounded).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.74))
                    .frame(minWidth: 48)
            }
        }
    }

    private var displayedFrame: Int {
        scrubPosition.map { Int($0.rounded()) } ?? selection
    }
}

private struct PlaybackControlCapsule<Content: View>: View {
    let maxWidth: CGFloat?
    private let content: Content

    init(
        maxWidth: CGFloat? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.maxWidth = maxWidth
        self.content = content()
    }

    var body: some View {
        content
            .foregroundStyle(.white.opacity(0.94))
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .frame(maxWidth: maxWidth)
            .glassEffect(.regular.interactive(), in: Capsule())
            .allowsWindowActivationEvents()
    }
}

private struct PlaybackToggleButton: View {
    let isPlaying: Bool
    let action: () -> Void
    let accessibilityLabel: String

    var body: some View {
        Button(action: action) {
            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 28, height: 28)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityIdentifier("viewer.playback.toggle")
    }
}
