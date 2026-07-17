import SwiftUI

struct FailureView: View {
    let assetName: String
    let message: String
    let openAnother: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 30, weight: .ultraLight))
                .foregroundStyle(.white.opacity(0.64))
            Text(assetName)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.white.opacity(0.9))
                .lineLimit(1)
            Text(message)
                .font(.system(size: 13))
                .foregroundStyle(.white.opacity(0.46))
                .multilineTextAlignment(.center)
            Button("Открыть другой файл", action: openAnother)
                .buttonStyle(PremiumButtonStyle())
        }
        .padding(40)
    }
}
