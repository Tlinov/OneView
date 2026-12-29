import CoreGraphics
import Foundation
@testable import OneView
import OneViewTestSupport
import Testing

struct SVGVectorBackgroundTests {
    @Test func surfaceReservationIncludesRowAndPagePadding() throws {
        for (width, height) in [(1, 1), (151, 105), (820, 681), (1440, 1040)] {
            let surface = try #require(SVGVectorSource.makeSurface(width: width, height: height))
            #expect(SVGVectorSource.surfaceCost(width: width, height: height) == surface.allocationSize)
        }
    }

    @Test func aFilteredForegroundIsCompositedOnceAfterTheBackground() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("glow-\(UUID()).svg")
        defer { try? FileManager.default.removeItem(at: file) }
        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" width="821" height="681">
          <defs>
            <linearGradient id="sky"><stop stop-color="#000"/><stop stop-color="#111" offset="1"/></linearGradient>
            <filter id="soft"><feGaussianBlur stdDeviation="1"/></filter>
          </defs>
          <rect width="821" height="681" fill="url(#sky)"/>
          <rect x="200" y="200" width="400" height="300" fill="#0000ff"/>
          <circle cx="400" cy="350" r="90" fill="#ff0000" filter="url(#soft)" opacity=".5"/>
          <rect x="401" y="348" width="4" height="4" fill="#00ff00"/>
        </svg>
        """
        try Data(svg.utf8).write(to: file)
        let vector = try #require(try SVGPreparedSourceLoader.loadSynchronously(file).vector)
        let result = try await vector.render(size: vector.size, backing: 1, magnification: 1, budget: .shared)
        let frame = try #require(result)
        let image = try #require(surfacePixels(frame))
        let data = try #require(image.dataProvider?.data)
        let bytes = try #require(CFDataGetBytePtr(data))
        let middle = bytes.advanced(by: 350 * image.bytesPerRow + 400 * 4)
        #expect(abs(Int(middle[0]) - 128) <= 1)
        #expect(middle[1] == 0)
        #expect(abs(Int(middle[2]) - 128) <= 1)
        #expect(middle[3] == 255)
        #expect(Array(UnsafeBufferPointer(start: middle + 8, count: 4)) == [0, 255, 0, 255])
    }

    @Test func drawingSplitInBandsPreservesTheGradientAndCoversEveryRow() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("bands-\(UUID()).svg")
        defer { try? FileManager.default.removeItem(at: file) }
        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" width="820" height="681">
          <defs><linearGradient id="g" x2="0" y2="1">
            <stop stop-color="#000"/><stop stop-color="#fff" offset="1"/>
          </linearGradient></defs>
          <rect width="820" height="681" fill="url(#g)"/>
          <path d="M400 0H420V681H400Z" fill="red"/>
        </svg>
        """
        try Data(svg.utf8).write(to: file)
        let vector = try #require(try SVGPreparedSourceLoader.loadSynchronously(file).vector)
        let frame = SVGVectorSource.Frame(width: 820, height: 681, backing: 1, scale: 1)
        #expect(vector.parallelBackground(in: frame).count == 2)
        let image = try await vector.render(size: vector.size, backing: 1, magnification: 1, budget: .shared)
        let surface = try #require(image)
        let result = try #require(surfacePixels(surface))
        let data = try #require(result.dataProvider?.data)
        let bytes = try #require(CFDataGetBytePtr(data))
        var previous = 0
        for row in 0 ..< result.height {
            let start = row * result.bytesPerRow
            let current = Int(bytes[start])
            guard abs(current - previous) <= 2, bytes[start + 3] == 255,
                  bytes[start + 410 * 4] == 255, bytes[start + 410 * 4 + 1] == 0
            else {
                Issue.record("Unexpected pixel at row \(row)")
                return
            }
            previous = current
        }
        #expect(previous >= 254)
    }
}
