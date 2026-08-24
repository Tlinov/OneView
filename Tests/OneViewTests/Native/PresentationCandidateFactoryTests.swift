import CoreGraphics
import Foundation
@testable import OneView
@testable import OneViewApplication
import Testing

struct PresentationCandidateFactoryTests {
    @MainActor
    @Test func oneFactoryBuildsAndTraceMapsAllSixPresentationFamilies() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-candidate-families-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let rasterURL = directory.appendingPathComponent("fixture.png")
        try Data().write(to: rasterURL)
        let pdfURL = try temporaryPDF(in: directory)
        let svgURL = directory.appendingPathComponent("fixture.svg")
        try Data("<svg xmlns='http://www.w3.org/2000/svg' width='20' height='10'/>".utf8)
            .write(to: svgURL)
        let textURL = directory.appendingPathComponent("fixture.txt")
        try Data("source".utf8).write(to: textURL)
        let videoURL = try #require(Bundle.module.url(
            forResource: "video-playback",
            withExtension: "mov",
            subdirectory: "Fixtures"
        ))
        let systemURL = directory.appendingPathComponent("fixture.unknown")
        try Data("opaque".utf8).write(to: systemURL)

        let sourceRepository = PresentationSourceRepository(
            systemPreviewSourceLoader: candidateSystemPreviewSource
        )
        let requests = [
            CandidateRequest(plan: .raster, url: rasterURL, family: .raster),
            CandidateRequest(plan: .pdf, url: pdfURL, family: .pdf),
            CandidateRequest(plan: .svg, url: svgURL, family: .svg),
            CandidateRequest(
                plan: .text(.source(.plain)),
                url: textURL,
                family: .text
            ),
            CandidateRequest(plan: .video, url: videoURL, family: .video),
            CandidateRequest(
                plan: .systemPreview,
                url: systemURL,
                family: .systemPreview
            ),
        ]

        for request in requests {
            let factory = PresentationCandidateFactory(
                resolver: PresentationResolver { _ in request.plan },
                sourceRepository: sourceRepository,
                rasterPipeline: RasterPipeline(decoder: CandidateRasterDecoder())
            )
            let candidate = try await factory.makeCandidate(
                for: ImageAsset(url: request.url),
                options: PresentationCandidateOptions()
            )
            #expect(family(of: candidate.presentation) == request.family)
            #expect(candidate.presentation?.traceFamily.rawValue == request.family.rawValue)
            await candidate.discard()
        }
    }

    @MainActor
    @Test func binaryTailBehindATextPrefixFallsBackToSystemPresentation() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-binary-tail-\(UUID().uuidString).txt")
        var data = Data(repeating: 0x61, count: 4096)
        data.append(contentsOf: [0x00, 0x01, 0x80])
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let sourceRepository = PresentationSourceRepository(
            systemPreviewSourceLoader: candidateSystemPreviewSource
        )
        let factory = PresentationCandidateFactory(sourceRepository: sourceRepository)

        let candidate = try await factory.makeCandidate(
            for: ImageAsset(url: url),
            options: PresentationCandidateOptions()
        )

        #expect(family(of: candidate.presentation) == .systemPreview)
        await candidate.discard()
    }

    @MainActor
    private func family(of presentation: PreparedPresentation?) -> CandidateFamily? {
        switch presentation {
        case .raster: .raster
        case .pdf: .pdf
        case .svg: .svg
        case .video: .video
        case .text: .text
        case .systemPreview: .systemPreview
        case nil: nil
        }
    }

    private func temporaryPDF(in directory: URL) throws -> URL {
        let url = directory.appendingPathComponent("fixture.pdf")
        let consumer = try #require(CGDataConsumer(url: url as CFURL))
        var mediaBox = CGRect(x: 0, y: 0, width: 200, height: 100)
        let context = try #require(CGContext(consumer: consumer, mediaBox: &mediaBox, nil))
        context.beginPDFPage(nil)
        context.endPDFPage()
        context.closePDF()
        return url
    }
}

private enum CandidateFamily: String, Equatable {
    case raster
    case pdf
    case svg
    case video
    case text
    case systemPreview
}

private struct CandidateRequest {
    let plan: PresentationPlan
    let url: URL
    let family: CandidateFamily
}

private struct CandidateRasterDecoder: RasterDecoder {
    func decode(_: URL, frameIndex: Int, maxPixelSize _: Int) async throws -> RasterDecode {
        let image = try #require(onePixelImage())
        return RasterDecode(
            image: image,
            sourceGeometry: .pixels(CGSize(width: 1, height: 1)),
            formatName: "fixture",
            frameIndex: frameIndex,
            frameCount: 1,
            frameDuration: nil,
            temporalModel: .still
        )
    }
}

private func onePixelImage() -> CGImage? {
    let context = CGContext(
        data: nil,
        width: 1,
        height: 1,
        bitsPerComponent: 8,
        bytesPerRow: 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )
    context?.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
    context?.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
    return context?.makeImage()
}

private func candidateSystemPreviewSource(
    _ url: URL,
    _: TaskPriority
) throws -> PresentationSourceRepository.SystemPreviewSource {
    let image = try #require(onePixelImage())
    return PresentationSourceRepository.SystemPreviewSource(
        sourceGeometry: .inferredPoints(CGSize(width: 1, height: 1)),
        sourceFingerprint: FileContentFingerprint.make(for: url),
        warmFrame: PassivePreviewArtifact(
            image: image,
            sourceGeometry: .inferredPoints(CGSize(width: 1, height: 1)),
            formatName: "TEST",
            itemIndex: 0,
            itemCount: 1
        )
    )
}
