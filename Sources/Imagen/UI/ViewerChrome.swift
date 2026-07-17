import SwiftUI

struct ViewerChrome: View {
    @EnvironmentObject private var viewer: ViewerModel
    @EnvironmentObject private var controls: ViewerControls
    let asset: ImageAsset
    let decoded: DecodedImage

    var body: some View {
        Group {
            if viewer.showsChrome {
                VStack {
                    topBar
                    Spacer()
                    bottomBar
                }
                .padding(.horizontal, 18)
                .padding(.top, 11)
                .padding(.bottom, 14)
                .allowsHitTesting(true)
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.16), value: viewer.showsChrome)
    }

    private var topBar: some View {
        HStack {
            Text(asset.name)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .contentShape(Capsule())
                .onTapGesture {
                    viewer.revealInFinder(asset)
                }
                .gesture(WindowDragGesture())
                .allowsWindowActivationEvents()
                .accessibilityAddTraits(.isButton)
                .accessibilityAction {
                    viewer.revealInFinder(asset)
                }
                .glassEffect(.regular.interactive(), in: Capsule())
                .help("Показать в Finder")
                .padding(.leading, 70)
            Spacer()
        }
    }

    private var bottomBar: some View {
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

            separator

            if decoded.frameCount > 1 {
                frameControls
                separator
            }

            metadata

            separator

            zoomControls
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var compactControls: some View {
        HStack(spacing: 7) {
            navigationControls

            separator

            if decoded.frameCount > 1 {
                frameControls
                separator
            }

            Text(decoded.formatName)
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundStyle(.secondary)

            separator

            zoomControls
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var minimalControls: some View {
        HStack(spacing: 7) {
            if decoded.frameCount > 1 {
                frameControls
                separator
            }

            previousButton
            nextButton

            separator

            zoomOutButton
            fitButton
            zoomInButton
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

    private var frameControls: some View {
        HStack(spacing: 7) {
            Button(action: viewer.showPreviousFrame) {
                Image(systemName: "chevron.up")
            }
            .disabled(!viewer.canShowPreviousFrame)
            .accessibilityLabel("Предыдущая страница или кадр")

            if decoded.isAnimated {
                Button(action: viewer.toggleAnimationPlayback) {
                    Image(systemName: viewer.isAnimationPlaying ? "pause.fill" : "play.fill")
                }
                .accessibilityLabel(viewer.isAnimationPlaying ? "Приостановить" : "Воспроизвести")
            }

            Text("\(decoded.frameIndex + 1)/\(decoded.frameCount)")
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundStyle(.secondary)
                .frame(minWidth: 34)

            Button(action: viewer.showNextFrame) {
                Image(systemName: "chevron.down")
            }
            .disabled(!viewer.canShowNextFrame)
            .accessibilityLabel("Следующая страница или кадр")
        }
    }

    private var previousButton: some View {
        Button(action: viewer.showPrevious) {
            Image(systemName: "chevron.left")
        }
        .disabled(!viewer.canShowPrevious)
        .accessibilityLabel("Предыдущее изображение")
    }

    private var nextButton: some View {
        Button(action: viewer.showNext) {
            Image(systemName: "chevron.right")
        }
        .disabled(!viewer.canShowNext)
        .accessibilityLabel("Следующее изображение")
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
            Text(decoded.formatName)
            Text("\(Int(decoded.sourcePixelSize.width)) × \(Int(decoded.sourcePixelSize.height))")
            if let size = asset.fileSize {
                Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
            }
            if decoded.frameCount > 1 {
                Text("\(decoded.frameCount) кадр.")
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
