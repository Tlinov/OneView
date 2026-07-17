import SwiftUI

struct EmptyViewerState: View {
    let open: () -> Void

    var body: some View {
        VStack(spacing: 22) {
            ZStack {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(Color.white.opacity(0.035))
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .stroke(Color.white.opacity(0.085), lineWidth: 1)
                Image(systemName: "photo.on.rectangle.angled")
                    .font(.system(size: 38, weight: .ultraLight))
                    .foregroundStyle(.white.opacity(0.76))
            }
            .frame(width: 102, height: 102)

            VStack(spacing: 7) {
                Text("Откройте изображение")
                    .font(.system(size: 20, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.92))
                Text("или перетащите его сюда")
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(.white.opacity(0.42))
            }

            Button("Выбрать файл", action: open)
                .buttonStyle(PremiumButtonStyle())
        }
    }
}

struct PremiumButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(Color.black.opacity(0.86))
            .padding(.horizontal, 17)
            .padding(.vertical, 9)
            .background(Color.white.opacity(configuration.isPressed ? 0.72 : 0.92))
            .clipShape(Capsule())
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
