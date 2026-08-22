import Foundation

enum PresentationPlan: Equatable {
    case raster
    case svg
    case video
    case text(TextDocumentFormat)
}

actor PresentationResolver {
    func resolve(_ url: URL) throws -> PresentationPlan {
        let signposter = PresentationInstrumentation.signposter
        let interval = signposter.beginInterval(
            "ResolveFormat",
            id: signposter.makeSignpostID()
        )
        defer { signposter.endInterval("ResolveFormat", interval) }

        let url = url.standardizedFileURL
        if url.pathExtension.lowercased() == "svg" {
            return .svg
        }

        let hintedKind = MediaFormatPolicy.kind(for: url)
        if let prefix = try? filePrefix(url, maximumCount: 4096) {
            if SVGSourceSniffer.recognizes(prefix) { return .svg }
            if prefix.starts(with: Data("%PDF-".utf8)) { return .raster }
        }

        switch hintedKind {
        case .image:
            return .raster
        case .video:
            return .video
        case let .text(format):
            return .text(format)
        case nil:
            break
        }

        _ = try filePrefix(url, maximumCount: 4096)
        throw ImageDecodingError.unsupported
    }

    private func filePrefix(_ url: URL, maximumCount: Int) throws -> Data {
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: url)
        } catch {
            throw ImageDecodingError.unreadable
        }
        defer { try? handle.close() }
        do {
            return try handle.read(upToCount: maximumCount) ?? Data()
        } catch {
            throw ImageDecodingError.unreadable
        }
    }
}
