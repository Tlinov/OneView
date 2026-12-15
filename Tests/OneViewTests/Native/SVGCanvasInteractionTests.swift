import AppKit
@testable import OneView
import Testing
import UniformTypeIdentifiers
@preconcurrency import WebKit

@MainActor
@Suite(.serialized)
struct SVGCanvasInteractionTests {
    @Test func runtimeStateScriptUsesImmutableSwiftEvidenceInsteadOfPageIdentifiers() async throws {
        let scriptedFixture = try ScriptedSVGFixture()
        let staticFixture = try StaticStyledSVGFixture()
        defer {
            scriptedFixture.cleanUp()
            staticFixture.cleanUp()
        }
        var scripts: [String] = []
        let probe = WebKitFrameProbe(javaScriptStarter: { _, script, completion in
            scripts.append(script)
            completion(.success([
                "ready": true,
                "hasAnimation": false,
                "hasInteraction": true,
            ]))
        })
        let scripted = try SVGPresentationController(
            source: SVGPreparedSourceLoader.loadSynchronously(scriptedFixture.url),
            autoplay: false,
            scriptPolicy: .isolated,
            frameProbe: probe
        )
        defer { scripted.invalidate() }
        let scriptedState = try await scripted.runtimeState()
        let disabled = try SVGPresentationController(
            source: SVGPreparedSourceLoader.loadSynchronously(staticFixture.url),
            autoplay: false,
            scriptPolicy: .disabled,
            frameProbe: probe
        )
        defer { disabled.invalidate() }
        _ = try await disabled.runtimeState()

        #expect(scriptedState.hasInteraction)
        #expect(scripts.count == 2)
        #expect(scripts[0].contains("const authoredScript = true;"))
        #expect(scripts[1].contains("const authoredScript = false;"))
        #expect(scripts.allSatisfy { !$0.contains("querySelectorAll('*')") })
        #expect(scripts.allSatisfy { !$0.contains("hasAttributeNS") })
        #expect(scripts.allSatisfy { !$0.contains("scriptPolicy.allowsJavaScript") })
        #expect(scripts.allSatisfy { !$0.contains("source.hasAuthoredScript") })
    }

    @Test func interactiveDocumentHandsPointerEventsToItsOneWebView() throws {
        let webView = WKWebView(frame: .zero)
        let canvas = SVGCanvasView(webView: webView)
        canvas.frame = CGRect(x: 0, y: 0, width: 320, height: 180)
        canvas.layoutSubtreeIfNeeded()
        let point = CGPoint(x: 160, y: 90)

        #expect(canvas.hitTest(point) === canvas.inputSurface)

        canvas.setDocumentInteraction(true)
        let interactiveTarget = try #require(canvas.hitTest(point))
        #expect(canvas.presentsInteractiveDocument)
        #expect(canvas.inputSurface.isHidden)
        #expect(
            interactiveTarget === webView
                || interactiveTarget.isDescendant(of: webView)
        )

        canvas.setDocumentInteraction(false)
        #expect(!canvas.presentsInteractiveDocument)
        #expect(canvas.hitTest(point) === canvas.inputSurface)
    }

    @Test func realWebSubviewScrollEventsUseTheOuterNavigationOwnerWithoutRubberBanding() throws {
        let webView = WKWebView(frame: .zero)
        let canvas = SVGCanvasView(webView: webView)
        let viewport = CGSize(width: 400, height: 200)
        let scrollView = ImageCanvasScrollView(frame: CGRect(origin: .zero, size: viewport))
        scrollView.contentScalingMode = .documentResize
        scrollView.documentView = canvas
        scrollView.updateImagePointSize(viewport)
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: viewport),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = scrollView
        NativeTestApplication.order(window)
        defer {
            canvas.invalidateInteractionRouting()
            window.orderOut(nil)
        }
        scrollView.layoutSubtreeIfNeeded()
        scrollView.fitImage()
        canvas.setDocumentInteraction(true)
        let webOrigin = webView.bounds.origin
        let point = canvas.convert(
            CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY),
            to: nil
        )
        let contentPoint = try #require(window.contentView).convert(point, from: nil)
        let target = try #require(window.contentView?.hitTest(contentPoint))
        #expect(target === webView || target.isDescendant(of: webView))
        var directions: [NavigationDirection] = []
        scrollView.navigateHorizontally = { directions.append($0) }
        let origin = scrollView.contentView.bounds.origin

        for (delta, phase) in [
            (CGFloat(20), NSEvent.Phase.began),
            (CGFloat(47), NSEvent.Phase.changed),
            (CGFloat(1), NSEvent.Phase.changed),
        ] {
            let event = try makeSVGScrollEvent(
                window: window,
                location: point,
                deltaX: delta,
                phase: phase
            )
            #expect(
                canvas.routeInteractiveDocumentEvent(
                    event,
                    in: window,
                    locationInWindow: point
                ) == nil
            )
        }

        #expect(directions == [.next])
        #expect(scrollView.contentView.bounds.origin == origin)
        #expect(webView.bounds.origin == webOrigin)
    }

    @Test(.requiresDesktop) func commandCopyFromTheRealWebSubviewWritesExactSourceAndStopsAfterInvalidation() throws {
        let fixture = try ScriptedSVGFixture()
        defer { fixture.cleanUp() }
        let source = try SVGPreparedSourceLoader.loadSynchronously(fixture.url)
        let presentation = SVGPresentationController(source: source, autoplay: false)
        let window = NSWindow(
            contentRect: CGRect(x: 100, y: 100, width: 320, height: 180),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = presentation.canvasView
        NativeTestApplication.order(window)
        defer {
            presentation.invalidate()
            NSPasteboard.general.clearContents()
            window.orderOut(nil)
        }
        presentation.canvasView.setDocumentInteraction(true)
        presentation.canvasView.layoutSubtreeIfNeeded()
        let webView = presentation.canvasView.renderingView
        let point = presentation.canvasView.convert(
            CGPoint(
                x: presentation.canvasView.bounds.midX,
                y: presentation.canvasView.bounds.midY
            ),
            to: nil
        )
        let contentPoint = try #require(window.contentView).convert(point, from: nil)
        let target = try #require(window.contentView?.hitTest(contentPoint))
        #expect(target === webView || target.isDescendant(of: webView))
        #expect(window.makeFirstResponder(target))
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let copy = try #require(NSEvent.keyEvent(
            with: .keyDown,
            location: point,
            modifierFlags: .command,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            characters: "c",
            charactersIgnoringModifiers: "c",
            isARepeat: false,
            keyCode: 8
        ))

        #expect(
            presentation.canvasView.routeInteractiveDocumentEvent(copy, in: window) == nil
        )

        #expect(
            pasteboard.data(forType: .init(UTType.svg.identifier)) == source.sourceData
        )
        #expect(pasteboard.string(forType: .fileURL) == fixture.url.absoluteString)

        presentation.invalidate()
        pasteboard.clearContents()
        #expect(
            presentation.canvasView.routeInteractiveDocumentEvent(copy, in: window) === copy
        )
        #expect(pasteboard.data(forType: .init(UTType.svg.identifier)) == nil)
    }
}

@MainActor
private func makeSVGScrollEvent(
    window: NSWindow,
    location: CGPoint,
    deltaX: CGFloat,
    phase: NSEvent.Phase
) throws -> NSEvent {
    let source = CGEventSource(stateID: .privateState)
    let cgEvent = try #require(CGEvent(
        scrollWheelEvent2Source: source,
        units: .pixel,
        wheelCount: 2,
        wheel1: 0,
        wheel2: Int32(deltaX),
        wheel3: 0
    ))
    cgEvent.flags = []
    cgEvent.setDoubleValueField(.scrollWheelEventPointDeltaAxis2, value: Double(deltaX))
    cgEvent.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
    let scrollPhase: Int64 = switch phase {
    case .began: 1
    case .changed: 2
    case .ended: 4
    case .cancelled: 8
    case .mayBegin: 128
    default: 0
    }
    cgEvent.setIntegerValueField(.scrollWheelEventScrollPhase, value: scrollPhase)
    cgEvent.setIntegerValueField(
        .mouseEventWindowUnderMousePointer,
        value: Int64(window.windowNumber)
    )
    cgEvent.location = window.convertPoint(toScreen: location)
    return try #require(NSEvent(cgEvent: cgEvent))
}
