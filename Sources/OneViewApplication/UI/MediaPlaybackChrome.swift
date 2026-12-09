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
                Spacer(minLength: 0)
                controls
                    .padding(.horizontal, 18)
                    .padding(.bottom, 14)
            }
        }
        .environment(\.colorScheme, .dark)
    }
}

struct AnimatedRasterViewerChrome: View {
    let asset: ImageAsset
    let presentation: RasterPresentation
    let select: (Int) -> Void
    let togglePlayback: () -> Void
    var onScrubbingChanged: (Bool) -> Void = { _ in }

    var body: some View {
        MediaPlaybackChrome(asset: asset, presentation: .raster(presentation)) {
            AnimatedFrameNavigator(
                animation: presentation.playback,
                count: presentation.container.frameCount,
                select: select,
                togglePlayback: togglePlayback,
                onScrubbingChanged: onScrubbingChanged
            )
        }
    }
}

struct ContinuousVideoViewerChrome: View {
    let asset: ImageAsset
    @ObservedObject var presentation: VideoPlaybackController
    var onScrubbingChanged: (Bool) -> Void = { _ in }

    var body: some View {
        MediaPlaybackChrome(asset: asset, presentation: .video(presentation)) {
            ContinuousVideoNavigator(
                presentation: presentation,
                onScrubbingChanged: onScrubbingChanged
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
    var onScrubbingChanged: (Bool) -> Void = { _ in }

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
                        onScrubbingChanged(editing)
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
        .onDisappear { onScrubbingChanged(false) }
    }

    private var displayedFrame: Int {
        scrubPosition.map { Int($0.rounded()) } ?? selection
    }
}

struct ContinuousVideoNavigator: View {
    @ObservedObject var presentation: VideoPlaybackController
    var onScrubbingChanged: (Bool) -> Void = { _ in }

    @State private var scrubPosition: Double?
    @State private var isScrubbing = false
    @State private var resumesPlaybackAfterScrub = false

    var body: some View {
        PlaybackControlCapsule(maxWidth: 720) {
            ViewThatFits(in: .horizontal) {
                fullControls
                compactControls
            }
        }
        .onDisappear { onScrubbingChanged(false) }
    }

    private var fullControls: some View {
        HStack(spacing: 10) {
            playbackToggle
            currentTimeLabel
            timeline(minimumWidth: 180)
            durationLabel
            muteToggle
        }
    }

    private var compactControls: some View {
        HStack(spacing: 10) {
            playbackToggle
            timeline(minimumWidth: 150)
            Text("\(formattedDisplayedTime) / \(formattedDuration)")
                .font(playbackTimeFont)
                .frame(minWidth: 76, alignment: .trailing)
                .accessibilityHidden(true)
        }
    }

    private var playbackToggle: some View {
        PlaybackToggleButton(
            isPlaying: presentation.isPlaying,
            action: presentation.togglePlayback,
            accessibilityLabel: OneViewL10n.string(
                presentation.isPlaying ? "viewer.pause" : "viewer.play"
            )
        )
    }

    private var currentTimeLabel: some View {
        Text(formattedDisplayedTime)
            .font(playbackTimeFont)
            .frame(minWidth: 42, alignment: .trailing)
            .accessibilityHidden(true)
    }

    private var durationLabel: some View {
        Text(formattedDuration)
            .font(playbackTimeFont)
            .frame(minWidth: 42, alignment: .leading)
            .accessibilityHidden(true)
    }

    private var playbackTimeFont: Font {
        .system(size: 11, weight: .medium, design: .rounded).monospacedDigit()
    }

    private func timeline(minimumWidth: CGFloat) -> some View {
        Slider(
            value: Binding(
                get: { displayedTime },
                set: { scrub(to: $0) }
            ),
            in: 0 ... max(presentation.duration, 0.001),
            onEditingChanged: { editing in
                if editing {
                    beginScrubbing()
                } else {
                    endScrubbing()
                }
            }
        )
        .controlSize(.regular)
        .tint(.white.opacity(0.92))
        .frame(minWidth: minimumWidth)
        .accessibilityLabel(OneViewL10n.string("viewer.video_position"))
        .accessibilityValue(OneViewL10n.string(
            "viewer.video_position_of",
            formattedDisplayedTime,
            formattedDuration
        ))
        .accessibilityIdentifier("viewer.playback.position")
    }

    private var muteToggle: some View {
        Button(action: presentation.toggleMuted) {
            Image(systemName: presentation.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                .font(.system(size: 14, weight: .semibold))
                .frame(width: 28, height: 28)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(OneViewL10n.string(
            presentation.isMuted ? "viewer.unmute" : "viewer.mute"
        ))
        .accessibilityIdentifier("viewer.playback.mute")
    }

    private var displayedTime: TimeInterval {
        scrubPosition ?? presentation.currentTime
    }

    private var formattedDisplayedTime: String {
        PlaybackTimeFormatter.string(seconds: displayedTime)
    }

    private var formattedDuration: String {
        PlaybackTimeFormatter.string(seconds: presentation.duration)
    }

    private func beginScrubbing() {
        guard !isScrubbing else { return }
        isScrubbing = true
        onScrubbingChanged(true)
        resumesPlaybackAfterScrub = presentation.isPlaying
        scrubPosition = presentation.currentTime
        if presentation.isPlaying {
            presentation.pause()
        }
    }

    private func scrub(to time: TimeInterval) {
        beginScrubbing()
        let target = min(max(time, 0), presentation.duration)
        scrubPosition = target
        presentation.seek(to: target)
    }

    private func endScrubbing() {
        guard isScrubbing else { return }
        let target = scrubPosition ?? presentation.currentTime
        let shouldResume = resumesPlaybackAfterScrub
        isScrubbing = false
        onScrubbingChanged(false)
        resumesPlaybackAfterScrub = false
        scrubPosition = nil
        presentation.seek(to: target)
        if shouldResume {
            presentation.play()
        }
    }
}

enum PlaybackTimeFormatter {
    static func string(seconds: TimeInterval) -> String {
        let totalSeconds = max(Int(seconds.isFinite ? seconds.rounded(.down) : 0), 0)
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%d:%02d", minutes, seconds)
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
