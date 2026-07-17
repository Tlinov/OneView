import SwiftUI

struct ViewerChrome: View {
    @EnvironmentObject private var viewer: ViewerModel
    @EnvironmentObject private var controls: ViewerControls
    let asset: ImageAsset
    let decoded: DecodedImage

    var body: some View {
        VStack {
            topBar
            Spacer()
            if viewer.showsDetails {
                bottomBar
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 11)
        .padding(.bottom, 14)
        .allowsHitTesting(true)
    }

    private var topBar: some View {
        HStack {
            Text(asset.name)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.68))
                .lineLimit(1)
                .padding(.leading, 70)
            Spacer()
            Button {
                withAnimation(.easeOut(duration: 0.18)) {
                    viewer.showsDetails.toggle()
                }
            } label: {
                Image(systemName: "info.circle")
            }
            .buttonStyle(ChromeIconButtonStyle())
        }
    }

    private var bottomBar: some View {
        HStack(spacing: 7) {
            Button(action: viewer.showPrevious) {
                Image(systemName: "chevron.left")
            }
            .disabled(!viewer.canShowPrevious)

            Text(positionLabel)
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundStyle(.white.opacity(0.42))
                .frame(minWidth: 34)

            Button(action: viewer.showNext) {
                Image(systemName: "chevron.right")
            }
            .disabled(!viewer.canShowNext)

            separator

            metadata

            separator

            Button { controls.perform(.zoomOut) } label: {
                Image(systemName: "minus")
            }
            Button { controls.perform(.fit) } label: {
                Image(systemName: "arrow.down.right.and.arrow.up.left")
            }
            .help("Вместить")
            Button { controls.perform(.actualSize) } label: {
                Text("1:1")
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
            }
            .help("Исходный размер")
            Button { controls.perform(.zoomIn) } label: {
                Image(systemName: "plus")
            }
        }
        .buttonStyle(ChromeIconButtonStyle())
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().stroke(Color.white.opacity(0.105), lineWidth: 0.7))
        .shadow(color: .black.opacity(0.28), radius: 18, y: 8)
        .fixedSize()
        .frame(maxWidth: .infinity)
    }

    private var separator: some View {
        Rectangle()
            .fill(Color.white.opacity(0.12))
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
        .foregroundStyle(.white.opacity(0.55))
        .padding(.horizontal, 4)
    }

    private var positionLabel: String {
        guard let index = viewer.selectedIndex else { return "—" }
        return "\(index + 1)/\(viewer.catalog.count)"
    }
}

struct ChromeIconButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.white.opacity(isEnabled ? (configuration.isPressed ? 0.48 : 0.78) : 0.18))
            .frame(minWidth: 26, minHeight: 26)
            .contentShape(Rectangle())
    }
}
