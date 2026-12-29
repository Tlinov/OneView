import AppKit
import WebKit

package struct TextReadingPosition: Equatable {
    let position: Int
    let top: Double
    let left: Double
}

package extension TextPresentationController {
    func onDocumentLink(_ handler: @escaping @MainActor (TextDocumentLink) -> Void) {
        surface.coordinator.referenceNavigator.openDocument = handler
    }

    var offersTextViews: Bool {
        document != nil
    }

    @discardableResult
    func setViewMode(_ mode: TextDocumentViewMode) async -> Bool {
        guard let document else { return false }
        viewModeRequest &+= 1
        let request = viewModeRequest
        guard await readingCommand("setDocumentView", argument: mode.rawValue) as? Bool == true,
              request == viewModeRequest, self.document === document
        else { return false }
        viewMode = mode
        return true
    }

    func copyDisplayedSelection() async {
        guard let text = await readingCommand("displayedSelection") as? String, !text.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    func readingPosition() async -> TextReadingPosition? {
        guard let value = await readingCommand("readingPosition", settlesViewport: true) as? [String: Any],
              let position = value["position"] as? Int, let top = value["top"] as? Double,
              let left = value["left"] as? Double else { return nil }
        return TextReadingPosition(position: position, top: top, left: left)
    }

    func restoreReadingPosition(_ value: TextReadingPosition) async {
        _ = await readingCommand("restoreReadingPosition", argument: [
            "position": value.position, "top": value.top, "left": value.left,
        ], settlesViewport: true)
    }

    func jumpToHeading(_ name: String) async -> Bool {
        await readingCommand("jumpToHeading", argument: name, settlesViewport: true) as? Bool == true
    }

    private func readingCommand(
        _ operation: String, argument: Any = NSNull(), settlesViewport: Bool = false
    ) async -> Any? {
        let coordinator = surface.coordinator
        let id = coordinator.activeDocumentID
        guard !id.isEmpty else { return nil }
        if settlesViewport {
            do {
                try await inputState.viewportController.waitForSettlement(timeout: .seconds(2))
            } catch { return nil }
            guard coordinator.activeDocumentID == id else { return nil }
        }
        let result = try? await coordinator.frameProbe.callAsyncJavaScript(
            """
            const bridge = window.OneViewDocumentBridge;
            if (bridge.activeDocumentID() !== id) return null;
            return await bridge[operation](argument, id);
            """,
            arguments: ["operation": operation, "argument": argument, "id": id],
            in: surface.renderingView, timeout: .seconds(2)
        )
        return coordinator.activeDocumentID == id ? result : nil
    }
}
