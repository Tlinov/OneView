import CoreGraphics
import Foundation

struct TextDocumentViewportUpdate: Equatable {
    static let prepareScript = """
    const bridge = window.OneViewDocumentBridge;
    if (!bridge || typeof bridge.prepareViewport !== 'function') {
      throw new Error('OneViewDocumentBridge.prepareViewport is unavailable');
    }
    return await bridge.prepareViewport(payload);
    """

    static let commitScript = """
    const bridge = window.OneViewDocumentBridge;
    if (!bridge || typeof bridge.commitViewport !== 'function') {
      throw new Error('OneViewDocumentBridge.commitViewport is unavailable');
    }
    return await bridge.commitViewport(revision);
    """

    static let stateScript = """
    const bridge = window.OneViewDocumentBridge;
    if (!bridge || typeof bridge.viewportState !== 'function') {
      throw new Error('OneViewDocumentBridge.viewportState is unavailable');
    }
    return bridge.viewportState();
    """

    let revision: Int
    let pageWidth: CGFloat
    let viewportSize: CGSize
    let anchor: CGPoint
    let resetsCamera: Bool
    let restoredScrollTop: CGFloat?

    var bridgePayload: [String: Any] {
        var payload: [String: Any] = [
            "version": TextDocumentBridgeUpdate.protocolVersion,
            "revision": revision,
            "pageWidth": Double(pageWidth),
            "viewportWidth": Double(viewportSize.width),
            "viewportHeight": Double(viewportSize.height),
            "anchorX": Double(anchor.x),
            "anchorY": Double(anchor.y),
            "resetsCamera": resetsCamera,
        ]
        if let restoredScrollTop {
            payload["restoredScrollTop"] = Double(restoredScrollTop)
        }
        return payload
    }
}

struct TextDocumentViewportSnapshot: Equatable {
    let appliedRevision: Int
    let scrollOffset: CGPoint
    let editorViewportSize: CGSize
    let visualViewportSize: CGSize

    init?(bridgeValue: Any?) {
        guard let value = bridgeValue as? [String: Any],
              let appliedRevision = (value["appliedRevision"] as? NSNumber)?.intValue,
              let scrollLeft = (value["scrollLeft"] as? NSNumber)?.doubleValue,
              let scrollTop = (value["scrollTop"] as? NSNumber)?.doubleValue,
              let viewportWidth = (value["viewportWidth"] as? NSNumber)?.doubleValue,
              let viewportHeight = (value["viewportHeight"] as? NSNumber)?.doubleValue,
              let visualWidth = (value["visualWidth"] as? NSNumber)?.doubleValue,
              let visualHeight = (value["visualHeight"] as? NSNumber)?.doubleValue
        else { return nil }
        self.appliedRevision = appliedRevision
        scrollOffset = CGPoint(x: scrollLeft, y: scrollTop)
        editorViewportSize = CGSize(width: viewportWidth, height: viewportHeight)
        visualViewportSize = CGSize(width: visualWidth, height: visualHeight)
    }
}
