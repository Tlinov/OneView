import AppKit
@testable import OneView
import PDFKit
import Testing

extension PDFPresentationIntegrationTests {
    @MainActor
    @Test func outlineWhitespaceUsesTheSameNativeDestinationAndHistoryInSidebarAndPopover() async throws {
        let url = try makeOutlinedDocument()
        defer { try? FileManager.default.removeItem(at: url) }
        let controller = OneViewContentController(fileURL: url, mode: .read)
        let visible = try #require(NSScreen.main?.visibleFrame)
        let frame = CGRect(x: visible.midX - 310, y: visible.midY - 210, width: 620, height: 420)
        let window = NSWindow(contentRect: frame, styleMask: [.titled, .resizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        controller.view.frame = CGRect(origin: .zero, size: frame.size)
        window.contentViewController = controller
        NativeTestApplication.present(window)
        defer {
            controller.suspend()
            window.orderOut(nil)
            window.close()
        }

        try await NativeTestApplication.withInputFocus(in: window) {
            try await waitForPDFPreparation { controller.state == .ready(url) }
            let view = try #require(outlineNativeView(OneViewPDFView.self, in: controller.view))
            let owner = try #require(view.owner)
            #expect(owner.pageIndex == 0)
            for width in [CGFloat(620), 400] {
                try await clickOutlineWhitespace(width: width, in: window, owner: owner)
            }
        }
    }
}

@MainActor
private func clickOutlineWhitespace(
    width: CGFloat, in window: NSWindow, owner: PDFPresentationController
) async throws {
    let view = owner.canvasView.pdfView
    let root = try #require(window.contentView)
    window.setContentSize(CGSize(width: width, height: 420))
    try await waitForPDFPreparation {
        root.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        return root.bounds.width == width && view.window === window
            && view.convert(view.bounds, to: root).height == root.bounds.height
    }
    let row = try await openNativeOutline(in: window)
    #expect((row.window === window) == (width >= 541))
    try await selectNativeOutlineWhitespace(row, owner: owner)
    if row.window !== window {
        let point = window.convertPoint(toScreen: view.convert(view.bounds.center, to: nil))
        try postOutlineClick(at: point, in: window)
        try await waitForPDFPreparation { !row.window.isVisible }
    }
    try await returnFromOutlineJump(owner: owner, in: window)
    if width >= 541 {
        try postOutlineNavigationCommand(in: window)
        try await waitForPDFPreparation { outlineNativeView(NSSegmentedControl.self, in: root) == nil }
    }
}

@MainActor
func selectNativeOutlineWhitespace(
    _ row: (window: NSWindow, view: NSOutlineView), owner: PDFPresentationController
) async throws {
    let view = owner.canvasView.pdfView
    let item = try #require(owner.outline.first)
    try await waitForPDFPreparation {
        row.window.contentView?.layoutSubtreeIfNeeded()
        row.window.displayIfNeeded()
        return row.view.numberOfRows == 1 && row.view.view(atColumn: 0, row: 0, makeIfNecessary: false) != nil
    }
    let rowRect = row.view.rect(ofRow: 0)
    let cell = try #require(row.view.view(atColumn: 0, row: 0, makeIfNecessary: false))
    let cellRect = row.view.convert(cell.bounds, from: cell)
    let labelWidth = (item.title as NSString).size(withAttributes: [
        .font: NSFont.systemFont(ofSize: NSFont.systemFontSize),
    ]).width
    // List's native 16 pt gutter belongs to its separator/background. The
    // reader action fills the actual content cell, retaining system insets.
    let click = CGPoint(x: cellRect.maxX - 6, y: cellRect.midY)
    #expect(click.x > cellRect.minX + labelWidth + row.view.indentationPerLevel + 12)
    #expect(cellRect.contains(click))
    #expect(rowRect.contains(click))
    #expect(row.view.visibleRect.contains(click))
    try postOutlineClick(at: row.window.convertPoint(toScreen: row.view.convert(click, to: nil)), in: row.window)
    do {
        try await waitForPDFPreparation { owner.pageIndex == 1 }
    } catch {
        let hit = row.view.hitTest(row.view.convert(click, to: row.view.superview))
        print("PDF outline action timeout: page=\(owner.pageIndex), selectedRow=\(row.view.selectedRow), "
            + "row=\(rowRect), cell=\(cellRect), click=\(click), hit=\(String(describing: hit))")
        printOutlineNativeGeometry(cell)
        throw error
    }
    #expect(view.currentPage === owner.document.page(at: 1))
    #expect(owner.canGoBack)
}

@MainActor
func openNativeOutline(in window: NSWindow) async throws -> (window: NSWindow, view: NSOutlineView) {
    try postOutlineNavigationCommand(in: window)
    try await waitForPDFPreparation {
        outlineNativeView(NSSegmentedControl.self, in: NSApp.windows.filter(\.isVisible)) != nil
    }
    let mode = try #require(outlineNativeView(NSSegmentedControl.self, in: NSApp.windows.filter(\.isVisible)))
    #expect(mode.view.segmentCount == 2)
    if mode.window === window, let root = window.contentView {
        let modeFrame = mode.view.convert(mode.view.bounds, to: root)
        let gapBelowToolbar = root.bounds.maxY - 58 - modeFrame.maxY
        #expect(gapBelowToolbar >= 0 && gapBelowToolbar <= 16)
    }
    let point = CGPoint(x: mode.view.bounds.minX + mode.view.bounds.width * 0.75, y: mode.view.bounds.midY)
    try postOutlineClick(at: mode.window.convertPoint(toScreen: mode.view.convert(point, to: nil)), in: mode.window)
    do {
        try await waitForPDFPreparation {
            outlineNativeView(NSOutlineView.self, in: NSApp.windows.filter(\.isVisible)) != nil
        }
    } catch {
        print("PDF outline native selection: selected=\(mode.view.selectedSegment), "
            + "tracking=\(mode.view.trackingMode.rawValue)")
        for window in NSApp.windows where window.isVisible {
            if let root = window.contentView { printOutlineNativeGeometry(root) }
        }
        throw error
    }
    return try #require(outlineNativeView(NSOutlineView.self, in: NSApp.windows.filter(\.isVisible)))
}

@MainActor
private func postOutlineNavigationCommand(in window: NSWindow) throws {
    // Use the sidebar button's native key equivalent. Row activation below
    // still goes through AppKit's mouse tracking on the rendered outline.
    let event = try #require(NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [.command, .control],
        timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: window.windowNumber, context: nil,
        characters: "s", charactersIgnoringModifiers: "s", isARepeat: false, keyCode: 1
    ))
    NSApp.sendEvent(event)
}

@MainActor
func returnFromOutlineJump(owner: PDFPresentationController, in window: NSWindow) async throws {
    // History uses the native PDF input path after leaving sidebar focus.
    #expect(NSApp.keyWindow === window)
    #expect(window.makeFirstResponder(owner.canvasView.pdfView))
    let back = try #require(NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: .command,
        timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: window.windowNumber, context: nil,
        characters: "[", charactersIgnoringModifiers: "[", isARepeat: false, keyCode: 33
    ))
    NSApp.sendEvent(back)
    try await waitForPDFPreparation { owner.pageIndex == 0 }
    #expect(owner.canGoForward)
}

@MainActor
func outlineNativeView<View: NSView>(_ type: View.Type, in root: NSView) -> View? {
    if let view = root as? View, !view.isHiddenOrHasHiddenAncestor { return view }
    return root.subviews.lazy.compactMap { outlineNativeView(type, in: $0) }.first
}

@MainActor
func outlineNativeView<View: NSView>(
    _ type: View.Type, in windows: [NSWindow]
) -> (window: NSWindow, view: View)? {
    for window in windows {
        if let root = window.contentView, let view = outlineNativeView(type, in: root) { return (window, view) }
    }
    return nil
}

@MainActor
private func printOutlineNativeGeometry(_ view: NSView, depth: Int = 0) {
    print("PDF outline native: \(String(repeating: " ", count: depth))\(type(of: view)), "
        + "frame=\(view.frame), hidden=\(view.isHiddenOrHasHiddenAncestor)")
    for child in view.subviews {
        printOutlineNativeGeometry(child, depth: depth + 1)
    }
}

@MainActor
private func postOutlineClick(at screenPoint: CGPoint, in window: NSWindow) throws {
    let location = window.convertPoint(fromScreen: screenPoint)
    let content = try #require(window.contentView)
    #expect(content.bounds.contains(content.convert(location, from: nil)))
    // Queue the pair before AppKit enters a control's mouse-tracking loop.
    // NSApplication dispatches both through its real native event path.
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        let event = try #require(NSEvent.mouseEvent(
            with: type, location: location, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil,
            eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0
        ))
        NSApp.postEvent(event, atStart: false)
    }
}

private extension CGRect {
    var center: CGPoint {
        CGPoint(x: midX, y: midY)
    }
}
