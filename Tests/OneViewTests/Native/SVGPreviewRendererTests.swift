import CoreGraphics
import Foundation
@testable import OneView
import Testing

struct SVGPreviewRendererTests {
    @Test func rasterizesPassiveSVGPreviewAtRequestedResolution() async throws {
        let url = try temporarySVG(
            """
            <svg xmlns="http://www.w3.org/2000/svg"
                 width="800" height="400" viewBox="0 0 800 400">
              <rect width="800" height="400" fill="#ff3b30"/>
              <path d="M 40 200 L 760 200" stroke="#ffffff" stroke-width="20"/>
            </svg>
            """
        )
        defer { try? FileManager.default.removeItem(at: url) }

        let decoded = try await SVGPreviewRenderer().render(
            url,
            itemIndex: 0,
            maxPixelSize: 200
        )

        #expect(decoded.sourceGeometry == .points(CGSize(width: 800, height: 400)))
        #expect(decoded.image.width == 200)
        #expect(decoded.image.height == 100)
        #expect(decoded.formatName == "SVG")
        #expect(decoded.itemCount == 1)

        let detail = try await SVGPreviewRenderer().render(
            url,
            itemIndex: 0,
            maxPixelSize: 1600
        )
        #expect(detail.sourceGeometry == decoded.sourceGeometry)
        #expect(detail.image.width == 1600)
        #expect(detail.image.height == 800)
    }

    @Test func rasterPipelineLeavesSVGToItsPassiveRenderer() async throws {
        let url = try temporarySVG(
            """
            <svg xmlns="http://www.w3.org/2000/svg"
                 width="320" height="640" viewBox="0 0 320 640">
              <circle cx="160" cy="320" r="120" fill="#0a84ff"/>
            </svg>
            """,
            pathExtension: "data"
        )
        defer { try? FileManager.default.removeItem(at: url) }

        await #expect(throws: PresentationPreparationError.self) {
            _ = try await RasterPipeline().decode(
                ImageAsset(url: url),
                frameIndex: 0,
                maxPixelSize: 640
            )
        }
        let decoded = try await SVGPreviewRenderer().render(
            url,
            itemIndex: 0,
            maxPixelSize: 640
        )

        #expect(decoded.sourceGeometry == .points(CGSize(width: 320, height: 640)))
        #expect(decoded.image.width == 320)
        #expect(decoded.image.height == 640)
    }

    @Test func ignoresNonSVGFilesAndAdditionalFrames() async throws {
        let decoder = SVGPreviewRenderer()

        await #expect(throws: PresentationPreparationError.unsupported) {
            _ = try await decoder.render(
                URL(fileURLWithPath: "/tmp/image.png"),
                itemIndex: 0,
                maxPixelSize: 200
            )
        }
        await #expect(throws: PresentationPreparationError.unsupported) {
            _ = try await decoder.render(
                URL(fileURLWithPath: "/tmp/image.svg"),
                itemIndex: 1,
                maxPixelSize: 200
            )
        }
    }

    private func temporarySVG(_ source: String, pathExtension: String = "svg") throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-svg-\(UUID().uuidString).\(pathExtension)")
        try Data(source.utf8).write(to: url)
        return url
    }
}
