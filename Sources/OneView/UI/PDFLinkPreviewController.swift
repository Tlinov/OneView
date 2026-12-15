import AppKit
import CoreGraphics
import Foundation
@preconcurrency import PDFKit

struct PDFJumpSnapshot: Equatable {
    let pageIndex: Int
    let normalizedX: CGFloat
    let normalizedY: CGFloat
    let viewportPoint: CGPoint
    let scaleFactor: CGFloat
    let windowCoupledScale: CGFloat
    let fitIntent: PDFFitIntent?
    let wasAtWindowCoupledScale: Bool
}

struct PDFLinkPreviewItem: Equatable {
    let id: String
    let targetPageIndex: Int
    let sectionTitle: String?
    let destinationPagePoint: CGPoint
    let anchorRectInReader: CGRect
    let snippetImage: CGImage
    let snippetPointSize: CGSize
    let isPinned: Bool

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id
            && lhs.targetPageIndex == rhs.targetPageIndex
            && lhs.sectionTitle == rhs.sectionTitle
            && lhs.anchorRectInReader == rhs.anchorRectInReader
            && lhs.isPinned == rhs.isPinned
    }
}

/// Owns sub-pixel internal jump history (`⌘[` / `⌘]`) and on-demand internal
/// destination previews (`⌥`-hover or Force Click over PDF internal links).
@MainActor
final class PDFLinkPreviewController: ObservableObject {
    private static let maximumHistoryDepth = 64
    private static let snippetAbovePoints: CGFloat = 34
    private static let snippetBelowPoints: CGFloat = 148

    @Published private(set) var activePreview: PDFLinkPreviewItem?
    @Published private(set) var isPointerInsideCard = false

    private struct SnippetCache {
        let key: String
        let image: CGImage
        let pointSize: CGSize
    }

    private(set) var backStack: [PDFJumpSnapshot] = []
    private(set) var forwardStack: [PDFJumpSnapshot] = []
    private var dismissTask: Task<Void, Never>?
    private var lastRenderedCache: SnippetCache?

    var hasBackHistory: Bool {
        !backStack.isEmpty
    }

    var hasForwardHistory: Bool {
        !forwardStack.isEmpty
    }

    func recordJump(from snapshot: PDFJumpSnapshot) {
        if backStack.last != snapshot {
            backStack.append(snapshot)
            if backStack.count > Self.maximumHistoryDepth {
                backStack.removeFirst(backStack.count - Self.maximumHistoryDepth)
            }
        }
        forwardStack.removeAll()
    }

    func popBack(current: PDFJumpSnapshot?) -> PDFJumpSnapshot? {
        guard let target = backStack.popLast() else { return nil }
        if let current {
            forwardStack.append(current)
        }
        return target
    }

    func popForward(current: PDFJumpSnapshot?) -> PDFJumpSnapshot? {
        guard let target = forwardStack.popLast() else { return nil }
        if let current {
            backStack.append(current)
        }
        return target
    }

    func resetForDocumentReload() {
        dismiss()
        lastRenderedCache = nil
    }

    func invalidate() {
        dismiss()
        lastRenderedCache = nil
        backStack.removeAll()
        forwardStack.removeAll()
    }

    func setPointerInsideCard(_ inside: Bool) {
        isPointerInsideCard = inside
        if inside {
            dismissTask?.cancel()
            dismissTask = nil
            return
        }
        let optionHeld = NSEvent.modifierFlags.contains(.option)
        if let preview = activePreview, !preview.isPinned, !optionHeld {
            scheduleUnpinnedDismiss()
        }
    }

    func dismiss() {
        dismissTask?.cancel()
        dismissTask = nil
        isPointerInsideCard = false
        if activePreview != nil {
            activePreview = nil
        }
    }

    func scheduleUnpinnedDismiss(delay: Duration = .milliseconds(130)) {
        guard let preview = activePreview, !preview.isPinned else { return }
        guard dismissTask == nil else { return }
        dismissTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: delay, clock: .continuous)
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            dismissTask = nil
            if !isPointerInsideCard, activePreview?.isPinned != true {
                activePreview = nil
            }
        }
    }

    struct ResolvedInternalLink {
        let annotationBoundsOnPage: CGRect
        let sourcePage: PDFPage
        let targetPage: PDFPage
        let targetPageIndex: Int
        let targetPoint: CGPoint
    }

    static func resolveInternalLink(
        at viewPoint: CGPoint,
        in pdfView: PDFView,
        document: PDFDocument
    ) -> ResolvedInternalLink? {
        guard let page = pdfView.page(for: viewPoint, nearest: false) else { return nil }
        let pagePoint = pdfView.convert(viewPoint, to: page)
        let hitAnnotation = page.annotation(at: pagePoint) ?? nearbyLinkAnnotation(at: pagePoint, on: page)
        let directDest = hitAnnotation.flatMap(destination(of:))
        if let annotation = hitAnnotation, let destination = directDest, let targetPage = destination.page {
            let targetIndex = document.index(for: targetPage)
            if targetIndex >= 0, targetIndex < document.pageCount {
                let resolvedPoint = clampedDestinationPoint(destination.point, on: targetPage)
                return ResolvedInternalLink(
                    annotationBoundsOnPage: annotation.bounds,
                    sourcePage: page,
                    targetPage: targetPage,
                    targetPageIndex: targetIndex,
                    targetPoint: resolvedPoint
                )
            }
        }
        guard let rawTarget = PDFInternalDestinationResolver.resolve(at: pagePoint, on: page, in: document),
              let targetPage = document.page(at: rawTarget.pageIndex)
        else { return nil }
        return ResolvedInternalLink(
            annotationBoundsOnPage: rawTarget.boundsOnPage,
            sourcePage: page,
            targetPage: targetPage,
            targetPageIndex: rawTarget.pageIndex,
            targetPoint: rawTarget.point
        )
    }

    private static func clampedDestinationPoint(_ rawPoint: CGPoint, on targetPage: PDFPage) -> CGPoint {
        let crop = targetPage.bounds(for: .cropBox)
        let validY = rawPoint.y.isFinite && abs(rawPoint.y) < 1_000_000
            && rawPoint.y >= crop.minY - 20 && rawPoint.y <= crop.maxY + 20
        let resolvedY = validY ? min(max(rawPoint.y, crop.minY), crop.maxY) : crop.maxY - 24
        let validX = rawPoint.x.isFinite && abs(rawPoint.x) < 1_000_000
            && rawPoint.x >= crop.minX - 20 && rawPoint.x <= crop.maxX + 20
        let resolvedX = validX ? min(max(rawPoint.x, crop.minX), crop.maxX) : crop.minX
        return CGPoint(x: resolvedX, y: resolvedY)
    }

    @discardableResult
    func presentPreview(
        for link: ResolvedInternalLink,
        in pdfView: PDFView,
        column: PDFContentColumn,
        sectionTitle: String?,
        pinned: Bool
    ) -> Bool {
        guard let document = pdfView.document else { return false }
        dismissTask?.cancel()
        dismissTask = nil

        let viewRect = pdfView.convert(link.annotationBoundsOnPage, from: link.sourcePage)
        // SwiftUI overlay uses top-left origin while AppKit PDFView uses bottom-left when !isFlipped.
        let readerY = pdfView.isFlipped ? viewRect.minY : (pdfView.bounds.height - viewRect.maxY)
        let anchorRect = CGRect(
            x: viewRect.minX,
            y: readerY,
            width: max(viewRect.width, 8),
            height: max(viewRect.height, 12)
        )

        let backingScale = max(pdfView.window?.backingScaleFactor ?? 2, 2)
        let roundedY = Int(link.targetPoint.y.rounded())
        let scaleTag = Int(backingScale * 10)
        let cacheKey = "\(ObjectIdentifier(document))|\(link.targetPageIndex)|\(roundedY)|\(scaleTag)"

        let rendered: (image: CGImage, pointSize: CGSize)
        if let cached = lastRenderedCache, cached.key == cacheKey {
            rendered = (cached.image, cached.pointSize)
        } else {
            guard let fresh = Self.renderDestinationSnippet(
                page: link.targetPage,
                targetPoint: link.targetPoint,
                column: column,
                backingScale: backingScale
            ) else {
                return false
            }
            lastRenderedCache = SnippetCache(key: cacheKey, image: fresh.image, pointSize: fresh.pointSize)
            rendered = fresh
        }

        activePreview = PDFLinkPreviewItem(
            id: cacheKey,
            targetPageIndex: link.targetPageIndex,
            sectionTitle: sectionTitle,
            destinationPagePoint: link.targetPoint,
            anchorRectInReader: anchorRect,
            snippetImage: rendered.image,
            snippetPointSize: rendered.pointSize,
            isPinned: pinned || (activePreview?.id == cacheKey && activePreview?.isPinned == true)
        )
        return true
    }

    static func renderDestinationSnippet(
        page: PDFPage,
        targetPoint: CGPoint,
        column: PDFContentColumn,
        backingScale: CGFloat
    ) -> (image: CGImage, pointSize: CGSize)? {
        let crop = page.bounds(for: .cropBox)
        guard crop.width > 4, crop.height > 4 else { return nil }

        let colMinX = crop.minX + crop.width * max(column.normalizedMinX - 0.02, 0)
        let colMaxX = crop.minX + crop.width * min(column.normalizedMaxX + 0.02, 1)
        let sliceWidth = max(colMaxX - colMinX, min(crop.width, 200))

        let desiredHeight = min(Self.snippetAbovePoints + Self.snippetBelowPoints, crop.height)
        var sliceMaxY = min(targetPoint.y + Self.snippetAbovePoints, crop.maxY)
        let sliceMinY = max(sliceMaxY - desiredHeight, crop.minY)
        sliceMaxY = min(sliceMinY + desiredHeight, crop.maxY)
        let sliceHeight = max(sliceMaxY - sliceMinY, 32)

        let pixelWidth = max(Int((sliceWidth * backingScale).rounded()), 1)
        let pixelHeight = max(Int((sliceHeight * backingScale).rounded()), 1)
        guard let context = CGContext(
            data: nil,
            width: pixelWidth,
            height: pixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
        context.scaleBy(x: backingScale, y: backingScale)
        // PDFPage.draw(with: .cropBox, to:) draws with crop.origin at (0, 0) when
        // shifted by (-colMinX, -sliceMinY) in page space.
        context.translateBy(x: -(colMinX - crop.minX), y: -(sliceMinY - crop.minY))
        if let cgPage = page.pageRef {
            context.translateBy(x: -crop.minX, y: -crop.minY)
            context.drawPDFPage(cgPage)
        } else {
            page.draw(with: .cropBox, to: context)
        }
        guard let image = context.makeImage() else { return nil }
        return (image, CGSize(width: sliceWidth, height: sliceHeight))
    }

    private static func nearbyLinkAnnotation(at point: CGPoint, on page: PDFPage) -> PDFAnnotation? {
        let hitRect = CGRect(x: point.x - 2.5, y: point.y - 2.5, width: 5, height: 5)
        return page.annotations.first { annotation in
            let hasDestination = annotation.destination != nil || annotation.action is PDFActionGoTo
            return annotation.bounds.intersects(hitRect) && hasDestination
        }
    }

    private static func destination(of annotation: PDFAnnotation) -> PDFDestination? {
        if let direct = annotation.destination, direct.page != nil {
            return direct
        }
        if let goTo = annotation.action as? PDFActionGoTo, goTo.destination.page != nil {
            return goTo.destination
        }
        return nil
    }
}
