import OneView
import SwiftUI

struct AnimatedRasterViewerChrome: View {
    let asset: ImageAsset
    let presentation: RasterPresentation
    let select: (Int) -> Void
    let togglePlayback: () -> Void

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                ViewerCenteredFileTitle(
                    asset: asset,
                    presentation: .raster(presentation)
                )
                Spacer(minLength: 0)
            }

            VStack(spacing: 0) {
                Spacer(minLength: 0)
                AnimatedFrameNavigator(
                    animation: presentation.playback,
                    count: presentation.container.frameCount,
                    select: select,
                    togglePlayback: togglePlayback
                )
                .padding(.horizontal, 18)
                .padding(.bottom, 14)
            }
        }
        .environment(\.colorScheme, .dark)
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
        HStack(spacing: 12) {
            Button(action: togglePlayback) {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 28, height: 28)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(OneViewL10n.string(
                isPlaying ? "viewer.pause" : "viewer.play"
            ))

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

            Text("\(displayedFrame + 1)/\(count)")
                .font(.system(size: 11, weight: .medium, design: .rounded).monospacedDigit())
                .foregroundStyle(.white.opacity(0.74))
                .frame(minWidth: 48)
        }
        .foregroundStyle(.white.opacity(0.94))
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .frame(maxWidth: 620)
        .glassEffect(.regular.interactive(), in: Capsule())
        .allowsWindowActivationEvents()
    }

    private var displayedFrame: Int {
        scrubPosition.map { Int($0.rounded()) } ?? selection
    }
}
