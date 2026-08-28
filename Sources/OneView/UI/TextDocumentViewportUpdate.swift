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
    let restoredScrollLeft: CGFloat?
    let restoredScrollTop: CGFloat?
    let restoredCameraRemainder: CGPoint?

    init(
        revision: Int,
        pageWidth: CGFloat,
        viewportSize: CGSize,
        anchor: CGPoint,
        resetsCamera: Bool,
        restoredScrollLeft: CGFloat? = nil,
        restoredScrollTop: CGFloat?,
        restoredCameraRemainder: CGPoint? = nil
    ) {
        self.revision = revision
        self.pageWidth = pageWidth
        self.viewportSize = viewportSize
        self.anchor = anchor
        self.resetsCamera = resetsCamera
        self.restoredScrollLeft = restoredScrollLeft
        self.restoredScrollTop = restoredScrollTop
        self.restoredCameraRemainder = restoredCameraRemainder
    }

    var bridgePayload: [String: Any] {
        var payload: [String: Any] = [
            "version": TextDocumentBridge.protocolVersion,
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
        if let restoredScrollLeft {
            payload["restoredScrollLeft"] = Double(restoredScrollLeft)
        }
        if let restoredCameraRemainder {
            payload["restoredCameraX"] = Double(restoredCameraRemainder.x)
            payload["restoredCameraY"] = Double(restoredCameraRemainder.y)
        }
        return payload
    }
}

struct TextDocumentViewportSnapshot: Equatable {
    let appliedRevision: Int
    let scrollOffset: CGPoint
    let editorViewportSize: CGSize
    let visualViewportSize: CGSize
    let cameraRemainder: CGPoint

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
        cameraRemainder = CGPoint(
            x: (value["scrollRemainderX"] as? NSNumber)?.doubleValue ?? 0,
            y: (value["scrollRemainderY"] as? NSNumber)?.doubleValue ?? 0
        )
    }
}

/// Exact native and CodeMirror camera state owned by the visible document.
/// A staged replacement carries it until commit or proves its restoration.
struct TextDocumentViewportCheckpoint {
    let magnification: CGFloat
    let renderer: TextDocumentViewportSnapshot
    let controller: TextDocumentViewportState.Checkpoint
}
