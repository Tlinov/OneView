import SwiftUI

/// A neutral opacity veil over the system material owned by the viewer window.
/// The material itself stays uniform; only more of it is revealed toward the bottom.
struct TextViewerWindowBackground: View {
    static let topOpacity = 0.72
    static let middleOpacity = 0.62
    static let bottomOpacity = 0.50

    var body: some View {
        LinearGradient(
            stops: [
                .init(color: .black.opacity(Self.topOpacity), location: 0),
                .init(color: .black.opacity(Self.middleOpacity), location: 0.58),
                .init(color: .black.opacity(Self.bottomOpacity), location: 1),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}
