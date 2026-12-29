import AppKit
import ImageIO
import OneView
import OneViewTestSupport
import Testing
import UniformTypeIdentifiers
import WebKit

struct OneViewEmbeddingTests {
    @Test func publicPreviewServiceReturnsABoundedPassiveImageFrame() async throws {
        let url = try temporaryPNG(width: 640, height: 320)
        defer { try? FileManager.default.removeItem(at: url) }
        let service = OneViewPreviewService()

        let first = try await service.preview(for: url, maximumPixelDimension: 128)
        let cached = try await service.preview(for: url, maximumPixelDimension: 128)

        #expect(first.kind == .image)
        #expect(first.formatName == "PNG")
        #expect(first.pixelSize == CGSize(width: 128, height: 64))
        #expect(first.sourceSize == CGSize(width: 640, height: 320))
        #expect(first.pageOrFrameCount == 1)
        #expect(first.image === cached.image)
    }

    @Test func cachedLargeImageProducesABoundedReusableThumbnail() async throws {
        let url = try temporaryPNG(width: 640, height: 320)
        defer { try? FileManager.default.removeItem(at: url) }
        let service = OneViewPreviewService()
        let large = try await service.preview(for: url, maximumPixelDimension: 512)
        let small = try await service.preview(for: url, maximumPixelDimension: 128)
        let repeated = try await service.preview(for: url, maximumPixelDimension: 128)
        let original = try await service.preview(for: url, maximumPixelDimension: 512)
        #expect(large.pixelSize == CGSize(width: 512, height: 256))
        #expect(small.pixelSize == CGSize(width: 128, height: 64))
        #expect(small.image === repeated.image)
        #expect(small.image !== large.image)
        #expect(original.image === large.image)
        #expect(small.sourceSize == large.sourceSize)
        #expect(small.formatName == large.formatName)
    }

    @MainActor
    @Test func publicContentControllerEditsAndPersistsPlainTextInsideItsOwnView() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-embedding-\(UUID().uuidString).txt")
        try Data("before".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let controller = OneViewContentController(fileURL: url, mode: .edit)
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 640, height: 480),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        defer { window.orderOut(nil) }
        window.contentViewController = controller
        NativeTestApplication.order(window)
        try await waitUntil("editable text surface") {
            controller.state == .ready(url) && findWebView(in: controller.view) != nil
        }
        let webView = try #require(findWebView(in: controller.view))
        _ = try await waitForTextRuntime(in: webView)

        try await replaceAllText(in: webView, with: "after")
        controller.setMode(.preview)
        try await waitUntil("saved passive preview") {
            controller.state == .ready(url) && controller.mode == .preview
        }

        #expect(try String(contentsOf: url, encoding: .utf8) == "after")
        #expect(findWebView(in: controller.view) == nil)
    }

    @MainActor
    @Test func publicSaveSynchronizesTheExactRendererSourceBeforeWriting() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-save-\(UUID().uuidString).txt")
        try Data("before".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let controller = OneViewContentController(fileURL: url, mode: .edit)
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 640, height: 480),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        defer {
            controller.suspend()
            window.orderOut(nil)
        }
        window.contentViewController = controller
        window.setContentSize(CGSize(width: 640, height: 480))
        NativeTestApplication.order(window)
        try await waitUntil("editable text before save") {
            controller.state == .ready(url) && findWebView(in: controller.view) != nil
        }
        let webView = try #require(findWebView(in: controller.view))
        _ = try await waitForTextRuntime(in: webView)
        try await replaceAllText(in: webView, with: "saved exactly")

        #expect(await controller.save())
        #expect(try String(contentsOf: url, encoding: .utf8) == "saved exactly")
        #expect(controller.mode == .edit)
        #expect(findWebView(in: controller.view) === webView)
    }

    @MainActor
    @Test func markdownPreviewUsesThePackagedRenderer() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-embedding-\(UUID().uuidString).md")
        try Data("# Embedded\n\nA **rendered** document.".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let frame = try await OneViewPreviewService().preview(
            for: url,
            maximumPixelDimension: 320
        )

        #expect(frame.kind == .markdown)
        #expect(frame.pixelSize.width > 0)
        #expect(frame.pixelSize.height > 0)
    }

    @MainActor
    @Test func readOnlyTextCanMoveToAnotherFileWithoutInventingAnEditFailure() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-read-transition-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let firstURL = directory.appendingPathComponent("first.txt")
        let secondURL = directory.appendingPathComponent("second.txt")
        try Data("first".utf8).write(to: firstURL)
        try Data("second".utf8).write(to: secondURL)

        let controller = OneViewContentController(fileURL: firstURL, mode: .read)
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 640, height: 480),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        defer {
            controller.suspend()
            window.orderOut(nil)
        }
        window.contentViewController = controller
        window.setContentSize(CGSize(width: 640, height: 480))
        NativeTestApplication.order(window)
        try await waitUntil("first read-only text") {
            controller.state == .ready(firstURL) && findWebView(in: controller.view) != nil
        }
        controller.view.layoutSubtreeIfNeeded()
        let firstWebView = try #require(findWebView(in: controller.view))
        #expect(controller.view.bounds.height > 0)
        #expect(firstWebView.bounds.height > 0)

        controller.setFileURL(secondURL)
        try await waitUntil("second read-only text") {
            controller.state == .ready(secondURL) && controller.fileURL == secondURL
        }

        #expect(controller.state == .ready(secondURL), "Observed \(controller.state)")
        #expect(controller.fileURL == secondURL, "Observed \(String(describing: controller.fileURL))")
        #expect(controller.mode == .read)
    }

    @MainActor
    @Test func readModeKeepsSVGAsALiveVectorWhilePreviewModeRemainsPassive() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-embedding-\(UUID().uuidString).svg")
        try Data(
            """
            <svg xmlns="http://www.w3.org/2000/svg" width="320" height="180">
              <circle id="moving" cx="20" cy="90" r="16">
                <animate attributeName="cx" from="20" to="300" dur="0.5s" repeatCount="indefinite"/>
              </circle>
            </svg>
            """.utf8
        ).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let controller = OneViewContentController(fileURL: url, mode: .read)
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 640, height: 420),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        defer {
            controller.suspend()
            window.orderOut(nil)
        }
        window.contentViewController = controller
        window.setContentSize(NSSize(width: 640, height: 420))
        NativeTestApplication.order(window)
        try await waitUntil("live SVG embedding") {
            controller.state == .ready(url) && findWebView(in: controller.view) != nil
        }
        if controller.state != .ready(url) {
            Issue.record("SVG embedding state: \(controller.state)")
        }
        let webView = try #require(findWebView(in: controller.view))
        let firstValue = try await webView.evaluateJavaScript(
            """
            document.getElementById('moving').cx.animVal.value
            """
        )
        let first = try #require(firstValue as? NSNumber).doubleValue
        try await Task.sleep(for: .milliseconds(180))
        let secondValue = try await webView.evaluateJavaScript(
            """
            document.getElementById('moving').cx.animVal.value
            """
        )
        let second = try #require(secondValue as? NSNumber).doubleValue
        #expect(abs(second - first) > 0.01)

        controller.setMode(.preview)
        try await waitUntil("passive SVG embedding") {
            controller.state == .ready(url)
                && findWebView(in: controller.view) == nil
                && findImageView(in: controller.view) != nil
        }
    }

    private func temporaryPNG(width: Int, height: Int) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-embedding-\(UUID().uuidString).png")
        let context = try #require(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(NSColor.systemIndigo.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let destination = try #require(CGImageDestinationCreateWithURL(
            url as CFURL,
            UTType.png.identifier as CFString,
            1,
            nil
        ))
        try CGImageDestinationAddImage(destination, #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(destination))
        return url
    }

    @MainActor
    private func waitUntil(
        _ description: String,
        timeout: Duration = .seconds(5),
        condition: () -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("Timed out waiting for \(description): \(condition())")
    }

    @MainActor
    private func findWebView(in view: NSView) -> WKWebView? {
        if let webView = view as? WKWebView { return webView }
        for subview in view.subviews {
            if let webView = findWebView(in: subview) { return webView }
        }
        return nil
    }

    @MainActor
    private func findImageView(in view: NSView) -> NSImageView? {
        if let imageView = view as? NSImageView { return imageView }
        for subview in view.subviews {
            if let imageView = findImageView(in: subview) { return imageView }
        }
        return nil
    }

    @MainActor
    private func waitForTextRuntime(in webView: WKWebView) async throws -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(4))
        while clock.now < deadline {
            let ready = try? await webView.evaluateJavaScript(
                "window.OneViewDocumentBridge?.inspect().editor.editable === true"
            ) as? Bool
            if ready == true { return true }
            try await Task.sleep(for: .milliseconds(20))
        }
        return false
    }
}
