import Foundation
import SwiftUI

struct MediaSequenceNavigator: View {
    let selection: Int
    let count: Int
    let isAnimated: Bool
    let isPlaying: Bool
    let compact: Bool
    let select: (Int) -> Void
    let showPrevious: () -> Void
    let showNext: () -> Void
    let togglePlayback: () -> Void

    var body: some View {
        if isAnimated {
            AnimatedFrameNavigator(
                selection: selection,
                count: count,
                isPlaying: isPlaying,
                compact: compact,
                select: select,
                showPrevious: showPrevious,
                showNext: showNext,
                togglePlayback: togglePlayback
            )
        } else {
            DocumentPageNavigator(
                selection: selection,
                count: count,
                compact: compact,
                select: select,
                showPrevious: showPrevious,
                showNext: showNext
            )
        }
    }
}

private struct DocumentPageNavigator: View {
    let selection: Int
    let count: Int
    let compact: Bool
    let select: (Int) -> Void
    let showPrevious: () -> Void
    let showNext: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Button(action: showPrevious) {
                Image(systemName: "chevron.left")
            }
            .disabled(selection == 0)
            .accessibilityLabel("Предыдущая страница")

            if compact {
                pageMenu
            } else {
                pageStrip
            }

            Button(action: showNext) {
                Image(systemName: "chevron.right")
            }
            .disabled(selection + 1 >= count)
            .accessibilityLabel("Следующая страница")
        }
    }

    private var pageStrip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 4) {
                    ForEach(0 ..< count, id: \.self) { index in
                        Button {
                            select(index)
                        } label: {
                            Text("\(index + 1)")
                                .font(.caption.monospacedDigit().weight(.medium))
                                .foregroundStyle(index == selection ? .primary : .secondary)
                                .frame(minWidth: 26, minHeight: 26)
                                .background(
                                    Color.primary.opacity(index == selection ? 0.12 : 0),
                                    in: Capsule()
                                )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Страница \(index + 1) из \(count)")
                        .id(index)
                    }
                }
            }
            .scrollIndicators(.hidden)
            .frame(width: min(max(CGFloat(count) * 30, 30), 190), height: 28)
            .onAppear { proxy.scrollTo(selection, anchor: .center) }
            .onChange(of: selection) { _, value in
                proxy.scrollTo(value, anchor: .center)
            }
        }
    }

    private var pageMenu: some View {
        Menu {
            ForEach(0 ..< count, id: \.self) { index in
                Button("Страница \(index + 1)") { select(index) }
            }
        } label: {
            Text("\(selection + 1)/\(count)")
                .font(.caption.monospacedDigit().weight(.medium))
                .foregroundStyle(.secondary)
                .frame(minWidth: 42)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .accessibilityLabel("Выбрать страницу")
    }
}

private struct AnimatedFrameNavigator: View {
    let selection: Int
    let count: Int
    let isPlaying: Bool
    let compact: Bool
    let select: (Int) -> Void
    let showPrevious: () -> Void
    let showNext: () -> Void
    let togglePlayback: () -> Void

    @State private var scrubPosition: Double?

    var body: some View {
        HStack(spacing: 6) {
            Button(action: showPrevious) {
                Image(systemName: "chevron.left")
            }
            .disabled(selection == 0)
            .accessibilityLabel("Предыдущий кадр")

            Button(action: togglePlayback) {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
            }
            .accessibilityLabel(isPlaying ? "Приостановить" : "Воспроизвести")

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
                .frame(width: 150)
                .accessibilityLabel("Кадр")
                .accessibilityValue("\(displayedFrame + 1) из \(count)")
            }

            Text("\(displayedFrame + 1)/\(count)")
                .font(.caption.monospacedDigit().weight(.medium))
                .foregroundStyle(.secondary)
                .frame(minWidth: 42)

            Button(action: showNext) {
                Image(systemName: "chevron.right")
            }
            .disabled(selection + 1 >= count)
            .accessibilityLabel("Следующий кадр")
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
            .accessibilityLabel(playback.isPlaying ? "Приостановить" : "Воспроизвести")

            Slider(
                value: Binding(
                    get: { playback.currentTime },
                    set: { playback.seek(to: $0) }
                ),
                in: 0 ... playback.duration,
                onEditingChanged: { editing in
                    if editing {
                        wasPlayingBeforeScrub = playback.isPlaying
                        playback.pause()
                    } else if wasPlayingBeforeScrub {
                        wasPlayingBeforeScrub = false
                        playback.play()
                    }
                }
            )
            .frame(width: compact ? 88 : 190)
            .accessibilityLabel("Позиция видео")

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
