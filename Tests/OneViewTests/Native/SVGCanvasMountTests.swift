import AppKit
@testable import OneView
import Testing

extension SVGWebEnvironmentTests {
    @Test func svgTransfersCanvasImmediatelyAndAcknowledgesOneCompletedUpdate() async {
        let coordinator = ZoomableSVGCanvas.Coordinator(lastCommandID: nil)
        let scroll = ImageCanvasScrollView()
        let canvas = NSView()
        let session = UUID()
        var updates: [Bool] = []
        var mounts = 0
        for expected in [true, false] {
            let changed = coordinator.update(
                scroll, canvas: canvas, sessionID: session,
                didMount: { mounts += 1 },
                operation: { changed in
                    updates.append(changed)
                    scroll.documentView = canvas
                }
            )
            #expect(changed == expected)
            #expect(scroll.documentView === canvas)
            #expect(mounts == 0)
        }
        #expect(updates == [true, false])
        await drainMountQueue()
        #expect(mounts == 1)
    }

    @Test func svgDropsRetiredDetachedAndDismantledMounts() async {
        let coordinator = ZoomableSVGCanvas.Coordinator(lastCommandID: nil)
        let scroll = ImageCanvasScrollView()
        let first = NSView()
        let second = NSView()
        let session = UUID()
        var mounts: [Int] = []
        func install(_ canvas: NSView, _ identity: UUID, _ index: Int) {
            _ = coordinator.update(
                scroll, canvas: canvas, sessionID: identity,
                didMount: { mounts.append(index) },
                operation: { _ in scroll.documentView = canvas }
            )
        }
        install(first, session, 1)
        install(second, session, 2)
        install(first, session, 3)
        install(first, UUID(), 4)
        await drainMountQueue()
        #expect(mounts == [4])

        install(second, session, 5)
        scroll.documentView = nil
        await drainMountQueue()
        #expect(mounts == [4])

        install(second, session, 6)
        await drainMountQueue()
        #expect(mounts == [4, 6])

        install(first, session, 7)
        ZoomableSVGCanvas.dismantleNSView(scroll, coordinator: coordinator)
        await drainMountQueue()
        #expect(mounts == [4, 6])
    }

    private func drainMountQueue() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }
}
