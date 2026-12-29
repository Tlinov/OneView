import AppKit
@testable import OneView
import Testing

@Suite(.serialized)
@MainActor
struct RasterRotationTests {
    @Test func layerAndCopiedPixelsHaveTheSameOrientationForEveryQuarterTurn() throws {
        let view = CanvasImageView(frame: CGRect(x: 0, y: 0, width: 4, height: 2))
        let original = try gradient()
        view.displayedImage = original
        let expected = [
            [[5, 6, 7, 8], [1, 2, 3, 4]],
            [[1, 5], [2, 6], [3, 7], [4, 8]],
            [[4, 3, 2, 1], [8, 7, 6, 5]],
            [[8, 4], [7, 3], [6, 2], [5, 1]],
        ]
        let layer = try #require(view.layer)
        let pasteboard = NSPasteboard(name: .init("oneview-rotation-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        for turns in 0 ... 3 {
            let rows = expected[turns]
            let width = rows[0].count
            let height = rows.count
            view.frame.size = CGSize(width: width, height: height)
            view.imageCanvasSetQuarterTurns(turns)
            view.layoutSubtreeIfNeeded()
            let context = try bitmap(width, height)
            if layer.contentsAreFlipped() {
                context.translateBy(x: 0, y: CGFloat(height))
                context.scaleBy(x: 1, y: -1)
            }
            layer.render(in: context)
            let rendered = try #require(context.makeImage())
            let oriented = try #require(view.renderedImage)
            #expect(try values(rendered) == rows)
            #expect(try values(oriented) == rows)
            view.copyContent(to: pasteboard)
            let images = pasteboard.readObjects(forClasses: [NSImage.self]) as? [NSImage]
            let copy = try #require(images?.first?.cgImage(forProposedRect: nil, context: nil, hints: nil))
            #expect(try values(copy) == rows)
            if turns > 0 {
                #expect(layer.sublayers?.first?.contents as AnyObject? === original)
                view.frame.size = CGSize(width: width * 20, height: height * 20)
                view.layoutSubtreeIfNeeded()
                let surface = try #require(layer.sublayers?.first)
                #expect(abs(surface.frame.width - view.bounds.width) < 0.0001)
                #expect(abs(surface.frame.height - view.bounds.height) < 0.0001)
            }
        }
    }

    @Test func renderedPixelsDoNotSurviveTheCopyOrLeakIntoTheNextFrame() throws {
        let view = CanvasImageView()
        weak var copied: CGImage?
        try autoreleasepool {
            view.displayedImage = try gradient()
            view.imageCanvasSetQuarterTurns(1)
            let image = try #require(view.renderedImage)
            copied = image
            #expect(image.width == 2 && image.height == 4)
        }
        #expect(copied == nil)
        view.imageCanvasSetQuarterTurns(0)
        let next = try #require(try bitmap(50, 25).makeImage())
        view.displayedImage = next
        view.imageCanvasSetQuarterTurns(1)
        let rotated = try #require(view.renderedImage)
        #expect(rotated.width == 25 && rotated.height == 50)
        #expect(view.layer?.sublayers?.first?.contents as AnyObject? === next)
        view.displayedImage = nil
        #expect(view.layer?.sublayers?.first == nil)
        #expect(view.renderedImage == nil)
    }

    @Test func rotationAndThumbnailsKeepHDRHeadroomAndProfile() async throws {
        let url = try HDRSampleImage.makeTemporaryPQHEIC()
        defer { try? FileManager.default.removeItem(at: url) }
        let source = try await ImageIORasterDecoder().decode(url, frameIndex: 0, maxPixelSize: 96).image
        let view = CanvasImageView()
        view.displayedImage = source
        view.imageCanvasSetQuarterTurns(-1)
        #expect(view.layer?.sublayers?.first?.preferredDynamicRange == .automatic)
        let rotated = try #require(view.renderedImage)
        let thumbnail = try #require(RasterBitmapTransform.thumbnail(source, maxPixelSize: 32))
        #expect(max(thumbnail.width, thumbnail.height) == 32)
        for image in [rotated, thumbnail] {
            #expect(image.contentHeadroom == source.contentHeadroom)
            #expect(image.bitsPerComponent == source.bitsPerComponent)
            #expect(image.colorSpace?.copyICCData() == source.colorSpace?.copyICCData())
        }
    }

    private func gradient() throws -> CGImage {
        let context = try bitmap(4, 2)
        for row in 0 ..< 2 {
            for column in 0 ..< 4 {
                context.setFillColor(red: CGFloat(row * 4 + column + 1) / 10, green: 0, blue: 0, alpha: 1)
                context.fill(CGRect(x: column, y: row, width: 1, height: 1))
            }
        }
        return try #require(context.makeImage())
    }

    private func bitmap(_ width: Int, _ height: Int) throws -> CGContext {
        try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
    }

    private func values(_ image: CGImage) throws -> [[Int]] {
        let context = try bitmap(image.width, image.height)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let rendered = try #require(context.makeImage())
        let bytes = try #require(rendered.dataProvider?.data) as Data
        return (0 ..< rendered.height).map { row in
            (0 ..< rendered.width).map { column in
                let red = bytes[row * rendered.bytesPerRow + column * 4]
                return Int((Double(red) * 10 / 255).rounded())
            }
        }
    }
}
