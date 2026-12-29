import AppKit
@testable import OneView
import Testing

extension SVGWebEnvironmentTests {
    @Test func sameSizeReplacementDropsOldInputAndAppliesTheFittedScaleAgain() async {
        let coordinator = ZoomableSVGCanvas.Coordinator(lastCommandID: nil)
        let scroll = ImageCanvasScrollView(frame: CGRect(x: 0, y: 0, width: 240, height: 160))
        scroll.contentScalingMode = .documentResize
        let first = SVGCanvasView()
        let second = SVGCanvasView()
        func install(_ canvas: SVGCanvasView) {
            _ = coordinator.update(
                scroll, canvas: canvas, sessionID: UUID(), didMount: {},
                operation: { _ in
                    scroll.replaceSVGDocument(canvas)
                    scroll.updateImagePointSize(CGSize(width: 480, height: 320))
                    scroll.fitImage()
                }
            )
        }
        install(first)
        #expect(first.intendedMagnification == 0.5)
        var commands = 0
        let oldCommand = coordinator.whileMounted(in: scroll) { commands += 1 }
        oldCommand()
        scroll.handleMagnificationGesture(phase: .began, magnification: 0, centeredAt: nil)
        scroll.handleMagnificationGesture(phase: .changed, magnification: 0.2, centeredAt: .zero)
        #expect(scroll.pendingMagnificationGestureFactor > 1)
        install(second)
        oldCommand()
        #expect(commands == 1)
        #expect(!scroll.magnificationGestureIsActive)
        #expect(scroll.magnificationDisplayLink == nil)
        #expect(scroll.pendingMagnificationGestureFactor == 1)
        #expect(scroll.pendingMagnificationGestureCenter == nil)
        scroll.flushMagnificationGesture()
        #expect(second.intendedMagnification == 0.5)
        #expect(second.frame.size == scroll.contentSize)
        let newCommand = coordinator.whileMounted(in: scroll) { commands += 1 }
        newCommand()
        ZoomableSVGCanvas.dismantleNSView(scroll, coordinator: coordinator)
        newCommand()
        #expect(commands == 2)
        await drainMountQueue()
    }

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
