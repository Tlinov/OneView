import AppKit
import SwiftUI

/// The single embedded display switch. It knows how each already-prepared
/// presentation is mounted, but it never resolves, loads, or owns format data.
@MainActor
final class EmbeddedPresentationRenderer {
    let view: NSView

    private weak var parentController: NSViewController?
    private let preparationHost = PresentationPreparationHostView()
    private var committedView: NSView?
    private var hostedController: NSHostingController<AnyView>?
    private var committedPresentation: PreparedPresentation?
    private(set) var hasExactContent = false

    init(parentController: NSViewController) {
        self.parentController = parentController
        let root = NSView()
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor.clear.cgColor
        view = root
        preparationHost.frame = root.bounds
        preparationHost.autoresizingMask = [.width, .height]
        root.addSubview(preparationHost)
    }

    func stage(_ presentation: PreparedPresentation?) {
        preparationHost.mount(presentation)
        if preparationHost.superview == nil {
            preparationHost.frame = view.bounds
            view.addSubview(
                preparationHost,
                positioned: .below,
                relativeTo: committedView
            )
        }
    }

    func commit(
        _ presentation: PreparedPresentation,
        asset: ImageAsset,
        allowsEditing: Bool
    ) {
        PresentationInstrumentation.measure("MountEmbeddedPresentation") {
            mountCommittedSurface(
                presentation,
                asset: asset,
                allowsEditing: allowsEditing
            )
        }
    }

    private func mountCommittedSurface(
        _ presentation: PreparedPresentation,
        asset: ImageAsset,
        allowsEditing: Bool
    ) {
        if reuseTextSurfaceIfPossible(presentation, allowsEditing: allowsEditing) {
            return
        }

        let surface = makeSurface(
            for: presentation,
            asset: asset,
            allowsEditing: allowsEditing
        )
        let previousView = committedView
        let previousController = hostedController
        surface.view.frame = view.bounds
        surface.view.autoresizingMask = [.width, .height]
        view.addSubview(surface.view)
        committedView = surface.view
        hostedController = surface.hostedController
        committedPresentation = presentation
        hasExactContent = true
        previousView?.removeFromSuperview()
        previousController?.removeFromParent()
        stage(nil)
    }

    func presentPassive(_ frame: OneViewPreviewFrame, fileURL: URL) {
        let imageView = NSImageView()
        imageView.image = NSImage(cgImage: frame.image, size: frame.sourceSize)
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.animates = false
        imageView.setAccessibilityRole(.image)
        imageView.setAccessibilityLabel(fileURL.lastPathComponent)
        replaceVisibleView(with: imageView, isExactContent: true)
    }

    func presentLoading() {
        let indicator = NSProgressIndicator()
        indicator.style = .spinning
        indicator.controlSize = .small
        indicator.startAnimation(nil)
        replaceVisibleView(with: centered(indicator), isExactContent: false)
    }

    func presentFailure(fileURL: URL, message: String) {
        let label = NSTextField(wrappingLabelWithString: message)
        label.alignment = .center
        label.textColor = .secondaryLabelColor
        label.maximumNumberOfLines = 4
        label.setAccessibilityLabel("\(fileURL.lastPathComponent): \(message)")
        replaceVisibleView(
            with: centered(label, width: 320),
            isExactContent: false
        )
    }

    func clear() {
        stage(nil)
        committedView?.removeFromSuperview()
        committedView = nil
        hostedController?.removeFromParent()
        hostedController = nil
        committedPresentation = nil
        hasExactContent = false
    }
}

private extension EmbeddedPresentationRenderer {
    struct Surface {
        let view: NSView
        let hostedController: NSHostingController<AnyView>?
    }

    func reuseTextSurfaceIfPossible(
        _ presentation: PreparedPresentation,
        allowsEditing: Bool
    ) -> Bool {
        guard let committedPresentation,
              committedPresentation.sharesLifecycleOwner(with: presentation),
              case let .text(controller) = presentation,
              let hostedController
        else { return false }
        controller.update(allowsEditing: allowsEditing, behavior: .staging)
        hostedController.rootView = textView(
            controller,
            allowsEditing: allowsEditing
        )
        self.committedPresentation = presentation
        hasExactContent = true
        stage(nil)
        return true
    }

    func makeSurface(
        for presentation: PreparedPresentation,
        asset: ImageAsset,
        allowsEditing: Bool
    ) -> Surface {
        switch presentation {
        case let .raster(raster):
            let scrollView = imageScrollView()
            let imageView = CanvasImageView()
            imageView.displayedImage = raster.frame.image
            imageView.assetURL = asset.url
            imageView.setAccessibilityRole(.image)
            imageView.setAccessibilityLabel(asset.name)
            scrollView.documentView = imageView
            scrollView.updateImagePointSize(raster.container.sourceGeometry.size)
            scrollView.fitImage()
            return Surface(view: scrollView, hostedController: nil)
        case let .pdf(controller):
            let scrollView = documentScrollView()
            scrollView.documentView = controller.canvasView
            scrollView.navigatePagesVertically = { [weak controller, weak scrollView] direction in
                guard let controller else { return }
                let target = controller.pageIndex + (direction == .next ? 1 : -1)
                guard controller.selectPage(at: target) else { return }
                scrollView?.updateImagePointSize(controller.sourceGeometry.size)
            }
            scrollView.canNavigatePagesVertically = { [weak controller] direction in
                guard let controller else { return false }
                let target = controller.pageIndex + (direction == .next ? 1 : -1)
                return target >= 0 && target < controller.pageCount
            }
            scrollView.verticalPageNavigationEnabled = true
            scrollView.updateImagePointSize(controller.sourceGeometry.size)
            scrollView.fitImage()
            return Surface(view: scrollView, hostedController: nil)
        case let .svg(controller):
            let scrollView = documentScrollView()
            controller.canvasView.inputSurface.performWindowDrag = { _ in }
            scrollView.documentView = controller.canvasView
            scrollView.updateImagePointSize(controller.source.sourceGeometry.size)
            scrollView.fitImage()
            return Surface(view: scrollView, hostedController: nil)
        case let .video(controller):
            return makeVideoSurface(controller, asset: asset)
        case let .text(controller):
            controller.update(allowsEditing: allowsEditing, behavior: .staging)
            let hosting = NSHostingController(
                rootView: textView(controller, allowsEditing: allowsEditing)
            )
            parentController?.addChild(hosting)
            return Surface(view: hosting.view, hostedController: hosting)
        case let .systemPreview(controller):
            let scrollView = documentScrollView()
            scrollView.documentView = controller.canvasView
            scrollView.updateImagePointSize(controller.sourceGeometry.size)
            scrollView.fitImage()
            return Surface(view: scrollView, hostedController: nil)
        }
    }

    func makeVideoSurface(
        _ controller: VideoPlaybackController,
        asset: ImageAsset
    ) -> Surface {
        let scrollView = imageScrollView()
        controller.canvasView.singleClick = { [weak controller] in
            controller?.togglePlayback()
        }
        controller.canvasView.inputSurface.performWindowDrag = { _ in }
        controller.canvasView.updateAccessibility(name: asset.name)
        scrollView.documentView = controller.canvasView
        let geometry = ImageSourceGeometry.pixels(controller.pixelSize)
        scrollView.updateImagePointSize(geometry.naturalPointSize(
            backingScale: scrollView.window?.backingScaleFactor
                ?? NSScreen.main?.backingScaleFactor
                ?? 1
        ))
        scrollView.fitImage()
        return Surface(view: scrollView, hostedController: nil)
    }

    func textView(
        _ controller: TextPresentationController,
        allowsEditing: Bool
    ) -> AnyView {
        AnyView(TextDocumentCanvas(
            presentation: controller,
            allowsEditing: allowsEditing,
            horizontalNavigationEnabled: false
        ))
    }

    func imageScrollView() -> ImageCanvasScrollView {
        let scrollView = ImageCanvasScrollView()
        scrollView.drawsBackground = false
        return scrollView
    }

    func documentScrollView() -> ImageCanvasScrollView {
        let scrollView = imageScrollView()
        scrollView.contentScalingMode = .documentResize
        return scrollView
    }

    func replaceVisibleView(with nextView: NSView, isExactContent: Bool) {
        let previousView = committedView
        let previousController = hostedController
        nextView.frame = view.bounds
        nextView.autoresizingMask = [.width, .height]
        view.addSubview(nextView)
        committedView = nextView
        hostedController = nil
        committedPresentation = nil
        hasExactContent = isExactContent
        previousView?.removeFromSuperview()
        previousController?.removeFromParent()
        stage(nil)
    }

    func centered(_ content: NSView, width: CGFloat? = nil) -> NSView {
        let container = NSView()
        content.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(content)
        var constraints = [
            content.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            content.centerYAnchor.constraint(equalTo: container.centerYAnchor),
        ]
        if let width {
            constraints.append(content.widthAnchor.constraint(lessThanOrEqualToConstant: width))
        }
        NSLayoutConstraint.activate(constraints)
        return container
    }
}
