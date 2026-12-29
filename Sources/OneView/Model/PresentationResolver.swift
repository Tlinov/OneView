@preconcurrency import AVFoundation
import Foundation
import ImageIO
import UniformTypeIdentifiers

package enum PresentationPlan: Equatable {
    case raster
    case pdf
    case svg
    case video
    case text(TextDocumentFormat)
    case systemPreview
}

private struct PresentationFilePrefix {
    let data: Data
    let isTruncated: Bool
}

package actor PresentationResolver {
    package typealias ResolutionOverride = @Sendable (URL) async throws -> PresentationPlan

    private let resolutionOverride: ResolutionOverride?

    package init() {
        resolutionOverride = nil
    }

    package init(resolutionOverride: ResolutionOverride?) {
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
        if try SVGSourceSniffer.recognizes(prefix.data, truncated: prefix.isTruncated, at: url) { return .svg }
        if prefix.data.starts(with: Data("%PDF-".utf8)) { return .pdf }

        if let declared = SupportedFormatsCatalog.definition(
            for: url.pathExtension.lowercased()
        ) {
            return await resolveDeclared(declared, url: url, prefix: prefix)
        }

        if imageIOCanOpen(url) { return .raster }
        let type = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType
        if type?.conforms(to: .movie) == true, await videoIsPlayable(url) {
            return .video
        }
        if let type, type.isDeclared, type != .data, type != .item {
            guard type.conforms(to: .plainText) || type.conforms(to: .sourceCode) else { return .systemPreview }
        }
        return TextDocumentLoader.recognizesUnclassifiedText(prefix.data, truncated: prefix.isTruncated)
            ? .text(.source(.plain)) : .systemPreview
    }

    private func resolveDeclared(
        _ format: SupportedFormatDefinition,
        url: URL,
        prefix: PresentationFilePrefix
    ) async -> PresentationPlan {
        switch format.runtimeHint {
        case .raster:
            imageIOCanOpen(url) ? .raster : .systemPreview
        case .pdf, .svg:
            // Their signatures were checked before this method. A file carrying
            // only the extension does not get silently flattened by ImageIO.
            .systemPreview
        case .video:
            await videoIsPlayable(url) ? .video : .systemPreview
        case .text:
            if TextDocumentLoader.hasReversibleTextEvidence(
                in: prefix.data,
                mayEndMidCharacter: prefix.isTruncated
            ), let documentFormat = TextDocumentFormat.detectExplicit(
                filenameExtension: format.extension
            ) {
                .text(documentFormat)
            } else {
                .systemPreview
            }
        }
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

    private func filePrefix(
        _ url: URL,
        maximumCount: Int
    ) throws -> PresentationFilePrefix {
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: url)
        } catch {
            throw PresentationPreparationError.unreadable
        }
        defer { try? handle.close() }
        do {
            let data = try handle.read(upToCount: maximumCount + 1) ?? Data()
            return PresentationFilePrefix(
                data: Data(data.prefix(maximumCount)),
                isTruncated: data.count > maximumCount
            )
        } catch {
            throw PresentationPreparationError.unreadable
        }
    }
}
