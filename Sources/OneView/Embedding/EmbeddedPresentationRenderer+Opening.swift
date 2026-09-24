import AppKit
import SwiftUI

extension EmbeddedPresentationRenderer {
    func beginOpening(cancel: @escaping () -> Void) {
        endOpening()
        if !hasExactContent {
            replaceVisibleView(with: NSHostingView(rootView: EmbeddedOpeningProgress(cancel: cancel)),
                               isExactContent: false)
            return
        }
        openingStatusTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            guard let self else { return }
            let host = NSHostingView(rootView: EmbeddedOpeningProgress(cancel: cancel))
            host.sizingOptions = []
            host.frame = CGRect(x: 0, y: max(0, view.bounds.height - 30), width: view.bounds.width, height: 30)
            host.autoresizingMask = [.width, .minYMargin]
            view.addSubview(host)
            openingStatusHost = host
        }
    }

    func endOpening() {
        openingStatusTask?.cancel()
        openingStatusTask = nil
        openingStatusHost?.removeFromSuperview()
        openingStatusHost = nil
    }
}

private struct EmbeddedOpeningProgress: View {
    let cancel: () -> Void
    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(OneViewL10n.string("viewer.opening")).font(.caption)
            Button(OneViewL10n.string("common.cancel"), action: cancel).buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.bar)
        .accessibilityIdentifier("viewer.opening")
    }
}
