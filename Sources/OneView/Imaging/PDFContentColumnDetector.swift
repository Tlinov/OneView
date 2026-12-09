import CoreGraphics
import Foundation
@preconcurrency import PDFKit

/// Normalized horizontal content column of a PDF document relative to each
/// page's displayed `.cropBox` width (`0 ... 1`).
struct PDFContentColumn: Equatable {
    let normalizedMinX: CGFloat
    let normalizedMaxX: CGFloat

    static let fullPage = Self(normalizedMinX: 0, normalizedMaxX: 1)

    var normalizedWidth: CGFloat {
        max(normalizedMaxX - normalizedMinX, 0.2)
    }

    var normalizedMidX: CGFloat {
        (normalizedMinX + normalizedMaxX) * 0.5
    }

    func displayedColumnRect(in pageSize: CGSize) -> CGRect {
        let width = max(pageSize.width, 1)
        let minX = min(max(normalizedMinX * width, 0), width)
        let maxX = min(max(normalizedMaxX * width, minX + 1), width)
        return CGRect(x: minX, y: 0, width: max(maxX - minX, 1), height: max(pageSize.height, 1))
    }
}

enum PDFContentColumnDetector {
    private static let gridWidth = 160
    private static let gridHeight = 220
    private static let inkLuminanceThreshold: UInt8 = 242
    private static let horizontalBreathingPoints: CGFloat = 18
    private static let minimumColumnWidthFraction: CGFloat = 0.34

    static func detect(url: URL, password: String? = nil, preferredPageIndex: Int = 0) -> PDFContentColumn {
        guard let document = CGPDFDocument(url.standardizedFileURL as CFURL) else {
            return .fullPage
        }
        if let password, document.isEncrypted {
            _ = password.withCString { document.unlockWithPassword($0) }
        }
        guard !document.isEncrypted || document.isUnlocked else {
            return .fullPage
        }
        return detect(in: document, preferredPageIndex: preferredPageIndex)
    }

    @MainActor
    static func detect(in document: PDFDocument, preferredPageIndex: Int = 0) -> PDFContentColumn {
        if let cgDocument = document.documentRef {
            return detect(in: cgDocument, preferredPageIndex: preferredPageIndex)
        }
        return detectFromTextBounds(in: document, preferredPageIndex: preferredPageIndex)
    }

    static func detect(in document: CGPDFDocument, preferredPageIndex: Int) -> PDFContentColumn {
        let count = document.numberOfPages
        guard count > 0 else { return .fullPage }

        let indices = sampledZeroBasedIndices(pageCount: count, preferred: preferredPageIndex)
        var minFractions: [CGFloat] = []
        var maxFractions: [CGFloat] = []
        minFractions.reserveCapacity(indices.count)
        maxFractions.reserveCapacity(indices.count)

        for zeroBased in indices {
            guard let page = document.page(at: zeroBased + 1),
                  let span = scanHorizontalInkSpan(of: page)
            else { continue }
            minFractions.append(span.minFraction)
            maxFractions.append(span.maxFraction)
        }

        return envelopeColumn(minFractions: minFractions, maxFractions: maxFractions)
    }

    @MainActor
    private static func detectFromTextBounds(in document: PDFDocument, preferredPageIndex: Int) -> PDFContentColumn {
        let count = document.pageCount
        guard count > 0 else { return .fullPage }
        let indices = sampledZeroBasedIndices(pageCount: count, preferred: preferredPageIndex)
        var minFractions: [CGFloat] = []
        var maxFractions: [CGFloat] = []

        for index in indices {
            guard let page = document.page(at: index) else { continue }
            let crop = page.bounds(for: .cropBox)
            guard crop.width > 1, crop.height > 1,
                  let selection = page.selection(for: crop)
            else { continue }
            let textBounds = selection.bounds(for: page).intersection(crop)
            guard !textBounds.isNull, !textBounds.isEmpty, textBounds.width > 4 else { continue }
            let paddedMin = max(textBounds.minX - horizontalBreathingPoints, crop.minX)
            let paddedMax = min(textBounds.maxX + horizontalBreathingPoints, crop.maxX)
            minFractions.append((paddedMin - crop.minX) / crop.width)
            maxFractions.append((paddedMax - crop.minX) / crop.width)
        }

        return envelopeColumn(minFractions: minFractions, maxFractions: maxFractions)
    }

    static func sampledZeroBasedIndices(pageCount: Int, preferred: Int) -> [Int] {
        guard pageCount > 0 else { return [] }
        let clampedPreferred = min(max(preferred, 0), pageCount - 1)
        if pageCount <= 3 {
            return Array(0 ..< pageCount)
        }
        // Skip cover page 0 when body pages exist unless the reader is on page 0
        // and no interior pages have ink.
        let bodyStart = pageCount >= 4 ? 1 : 0
        let bodySpan = max(pageCount - 1 - bodyStart, 1)
        var candidates: [Int] = [
            bodyStart,
            bodyStart + bodySpan / 4,
            bodyStart + bodySpan / 2,
            bodyStart + (bodySpan * 3) / 4,
            pageCount - 1,
        ]
        if clampedPreferred >= bodyStart {
            candidates.append(clampedPreferred)
            if clampedPreferred + 1 < pageCount { candidates.append(clampedPreferred + 1) }
        } else {
            candidates.append(0)
        }
        var unique: [Int] = []
        for index in candidates where !unique.contains(index) {
            unique.append(index)
        }
        return Array(unique.prefix(7))
    }

    private static func scanHorizontalInkSpan(
        of page: CGPDFPage
    ) -> (minFraction: CGFloat, maxFraction: CGFloat)? {
        let crop = page.getBoxRect(.cropBox)
        let rotation = ((page.rotationAngle % 360) + 360) % 360
        let displayedSize = (rotation == 90 || rotation == 270)
            ? CGSize(width: crop.height, height: crop.width)
            : crop.size
        guard displayedSize.width > 2, displayedSize.height > 2 else { return nil }

        var pixels = [UInt8](repeating: 255, count: gridWidth * gridHeight)
        let rendered = pixels.withUnsafeMutableBytes { rawBuffer -> Bool in
            guard let baseAddress = rawBuffer.baseAddress,
                  let context = CGContext(
                      data: baseAddress,
                      width: gridWidth,
                      height: gridHeight,
                      bitsPerComponent: 8,
                      bytesPerRow: gridWidth,
                      space: CGColorSpaceCreateDeviceGray(),
                      bitmapInfo: CGImageAlphaInfo.none.rawValue
                  )
            else { return false }

            context.setFillColor(gray: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: gridWidth, height: gridHeight))
            context.interpolationQuality = .low

            let targetRect = CGRect(x: 0, y: 0, width: CGFloat(gridWidth), height: CGFloat(gridHeight))
            let transform = page.getDrawingTransform(.cropBox, rect: targetRect, rotate: 0, preserveAspectRatio: false)
            context.concatenate(transform)
            context.drawPDFPage(page)
            return true
        }
        guard rendered else { return nil }

        // Ignore the outermost 1 pixel border to filter scan/crop-box hairline artifacts,
        // and require at least 2 ink pixels in a column so stray dust does not widen margins.
        var columnInkCounts = [Int](repeating: 0, count: gridWidth)
        for row in 2 ..< (gridHeight - 2) {
            let rowOffset = row * gridWidth
            for col in 1 ..< (gridWidth - 1) where pixels[rowOffset + col] < inkLuminanceThreshold {
                columnInkCounts[col] += 1
            }
        }

        let minColumnHits = 2
        guard let firstCol = (1 ..< (gridWidth - 1)).first(where: { columnInkCounts[$0] >= minColumnHits }),
              let lastCol = (1 ..< (gridWidth - 1)).last(where: { columnInkCounts[$0] >= minColumnHits }),
              firstCol <= lastCol
        else { return nil }

        let rawMinPoints = (CGFloat(firstCol) / CGFloat(gridWidth)) * displayedSize.width
        let rawMaxPoints = (CGFloat(lastCol + 1) / CGFloat(gridWidth)) * displayedSize.width
        let paddedMin = max(rawMinPoints - horizontalBreathingPoints, 0)
        let paddedMax = min(rawMaxPoints + horizontalBreathingPoints, displayedSize.width)
        return (
            minFraction: paddedMin / displayedSize.width,
            maxFraction: paddedMax / displayedSize.width
        )
    }

    private static func envelopeColumn(
        minFractions: [CGFloat],
        maxFractions: [CGFloat]
    ) -> PDFContentColumn {
        guard !minFractions.isEmpty, minFractions.count == maxFractions.count else {
            return .fullPage
        }
        let minX = minFractions.min() ?? 0
        let maxX = maxFractions.max() ?? 1
        let clampedMin = min(max(minX, 0), 0.8)
        let clampedMax = min(max(maxX, clampedMin + minimumColumnWidthFraction), 1)
        if clampedMax - clampedMin >= 0.96 {
            return .fullPage
        }
        return PDFContentColumn(normalizedMinX: clampedMin, normalizedMaxX: clampedMax)
    }
}
