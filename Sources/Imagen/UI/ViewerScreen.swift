import SwiftUI
import UniformTypeIdentifiers

struct ViewerScreen: View {
    @EnvironmentObject private var viewer: ViewerModel
    @EnvironmentObject private var controls: ViewerControls

    var body: some View {
        ZStack {
            ViewerBackground()

            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if case let .ready(asset, decoded) = viewer.state {
                ViewerChrome(asset: asset, decoded: decoded)
                    .environmentObject(viewer)
                    .environmentObject(controls)
                    .transition(.opacity)
            }

            if viewer.isDropTargeted {
                dropHighlight
            }
        }
        .ignoresSafeArea()
        .onDrop(
            of: [UTType.fileURL],
            isTargeted: $viewer.isDropTargeted,
            perform: viewer.acceptDrop
        )
    }

    @ViewBuilder
    private var content: some View {
        switch viewer.state {
        case .empty:
            EmptyViewerState { viewer.presentOpenPanel() }
        case .loading:
            ProgressView()
                .controlSize(.small)
                .tint(.white.opacity(0.72))
        case let .ready(asset, decoded):
            ZoomableImageCanvas(
                image: decoded.image,
                sourcePixelSize: decoded.sourcePixelSize,
                command: controls.canvasCommand,
                resizeWindow: controls.resizeWindowForMagnification,
                accessibilityName: asset.name
            )
            .id(asset.id)
            .padding(.top, 36)
            .padding(.bottom, viewer.showsDetails ? 72 : 30)
        case let .failed(asset, message):
            FailureView(assetName: asset.name, message: message) {
                viewer.presentOpenPanel()
            }
        }
    }

    private var dropHighlight: some View {
        RoundedRectangle(cornerRadius: 22, style: .continuous)
            .stroke(Color.white.opacity(0.58), style: StrokeStyle(lineWidth: 1.5, dash: [8, 7]))
            .background(Color.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 22))
            .padding(18)
            .allowsHitTesting(false)
            .transition(.opacity)
    }
}

private struct ViewerBackground: View {
    var body: some View {
        ZStack {
            Color(red: 0.032, green: 0.034, blue: 0.04)
            RadialGradient(
                colors: [Color.white.opacity(0.035), .clear],
                center: .topLeading,
                startRadius: 10,
                endRadius: 760
            )
        }
    }
}
