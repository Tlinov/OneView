@preconcurrency import AVFoundation
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum PresentationPlan: Equatable {
    case raster
    case pdf
    case svg
    case video
    case text(TextDocumentFormat)
    case systemPreview
}

actor PresentationResolver {
    typealias ResolutionOverride = @Sendable (URL) async throws -> PresentationPlan

    private let resolutionOverride: ResolutionOverride?

    init(resolutionOverride: ResolutionOverride? = nil) {
        self.resolutionOverride = resolutionOverride
    }

    func resolve(_ url: URL) async throws -> PresentationPlan {
        let signposter = PresentationInstrumentation.signposter
        let interval = signposter.beginInterval(
            "ResolveFormat",
            id: signposter.makeSignpostID()
        )
        defer { signposter.endInterval("ResolveFormat", interval) }

        if let resolutionOverride {
            return try await resolutionOverride(url.standardizedFileURL)
        }

        let url = url.standardizedFileURL
        let prefix = try filePrefix(url, maximumCount: 4096)
        let hintedKind = MediaFormatPolicy.kind(for: url)
        if SVGSourceSniffer.recognizes(prefix) { return .svg }
        if prefix.starts(with: Data("%PDF-".utf8)) { return .pdf }

        switch hintedKind {
        case .image:
            if imageIOCanOpen(url) { return .raster }
            return .systemPreview
        case .video:
            return await videoIsPlayable(url) ? .video : .systemPreview
        case let .text(format):
            return .text(format)
        case nil:
            break
        }

        if imageIOCanOpen(url) { return .raster }
        let type = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType
        if type?.conforms(to: .movie) == true, await videoIsPlayable(url) {
            return .video
        }
        return .systemPreview
    }

    private func imageIOCanOpen(_ url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [
            kCGImageSourceShouldCache: false,
        ] as CFDictionary) else { return false }
        return CGImageSourceGetCount(source) > 0
    }

    private func videoIsPlayable(_ url: URL) async -> Bool {
        let asset = AVURLAsset(url: url)
        return await (try? asset.load(.isPlayable)) == true
    }

    private func filePrefix(_ url: URL, maximumCount: Int) throws -> Data {
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: url)
        } catch {
            throw PresentationPreparationError.unreadable
        }
        defer { try? handle.close() }
        do {
            return try handle.read(upToCount: maximumCount) ?? Data()
        } catch {
            throw PresentationPreparationError.unreadable
        }
    }
}
