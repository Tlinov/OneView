import CoreGraphics
import Foundation
@testable import OneView
import Testing

struct SVGVectorBackgroundTests {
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
        let result = try #require(image)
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
