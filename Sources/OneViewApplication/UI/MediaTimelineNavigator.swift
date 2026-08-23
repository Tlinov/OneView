import Foundation
import OneView
import SwiftUI

struct AnimatedFrameNavigator: View {
    @ObservedObject var animation: AnimationPlayback
    let count: Int
    let compact: Bool
    let select: (Int) -> Void
    let showPrevious: () -> Void
    let showNext: () -> Void
    let togglePlayback: () -> Void

    @State private var scrubPosition: Double?

    private var selection: Int {
        animation.targetFrameIndex
    }

    private var isPlaying: Bool {
        animation.isPlaying
    }

    var body: some View {
        HStack(spacing: 6) {
            Button(action: showPrevious) {
                Image(systemName: "chevron.left")
            }
            .disabled(selection == 0)
            .accessibilityLabel(OneViewL10n.string("viewer.previous_frame"))

            Button(action: togglePlayback) {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
            }
            .accessibilityLabel(OneViewL10n.string(
                isPlaying ? "viewer.pause" : "viewer.play"
            ))

            if !compact {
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
                .frame(minWidth: 150, maxWidth: 420)
                .accessibilityLabel(OneViewL10n.string("viewer.frame"))
                .accessibilityValue(OneViewL10n.string(
                    "viewer.position_of",
                    Int64(displayedFrame + 1),
                    Int64(count)
                ))
            }

            Text("\(displayedFrame + 1)/\(count)")
                .font(.caption.monospacedDigit().weight(.medium))
                .foregroundStyle(.secondary)
                .frame(minWidth: 42)

            Button(action: showNext) {
                Image(systemName: "chevron.right")
            }
            .disabled(selection + 1 >= count)
            .accessibilityLabel(OneViewL10n.string("viewer.next_frame"))
        }
    }

    private var displayedFrame: Int {
        scrubPosition.map { Int($0.rounded()) } ?? selection
    }
}

struct VideoTimelineNavigator: View {
    @ObservedObject var playback: VideoPlaybackController
    let compact: Bool

    @State private var wasPlayingBeforeScrub = false

    var body: some View {
        HStack(spacing: 7) {
            Button(action: playback.togglePlayback) {
                Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
            }
            .accessibilityLabel(OneViewL10n.string(
                playback.isPlaying ? "viewer.pause" : "viewer.play"
            ))

            Slider(
                value: Binding(
                    get: { playback.currentTime },
                    set: { playback.previewSeek(to: $0) }
                ),
                in: 0 ... playback.duration,
                onEditingChanged: { editing in
                    if editing {
                        wasPlayingBeforeScrub = playback.isPlaying
                        playback.pause()
                    } else {
                        playback.commitPreviewSeek()
                        if wasPlayingBeforeScrub {
                            wasPlayingBeforeScrub = false
                            playback.play()
                        }
                    }
                }
            )
            .frame(minWidth: compact ? 88 : 190, maxWidth: compact ? 150 : 560)
            .accessibilityLabel(OneViewL10n.string("viewer.video_position"))

            Text("\(timeLabel(playback.currentTime)) / \(timeLabel(playback.duration))")
                .font(.caption.monospacedDigit().weight(.medium))
                .foregroundStyle(.secondary)
                .fixedSize()
        }
    }

    private func timeLabel(_ time: TimeInterval) -> String {
        let seconds = max(Int(time.rounded(.down)), 0)
        let hours = seconds / 3600
        let minutes = seconds % 3600 / 60
        let remainder = seconds % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, remainder)
        }
        return String(format: "%d:%02d", minutes, remainder)
    }
}
