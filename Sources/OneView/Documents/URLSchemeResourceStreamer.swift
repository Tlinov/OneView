import Foundation

struct URLSchemeResource {
    enum Storage {
        case data(Data)
        case file(FileHandle)
    }

    let storage: Storage
    let mimeType: String
    let size: Int

    init(data: Data, mimeType: String) {
        storage = .data(data)
        self.mimeType = mimeType
        size = data.count
    }

    init(fileHandle: FileHandle, mimeType: String, size: Int) {
        storage = .file(fileHandle)
        self.mimeType = mimeType
        self.size = size
    }
}

/// The one byte-range and streaming mechanism used by WebKit document schemes.
/// The resource owner supplies an already-open exact file handle; this type
/// streams that descriptor directly on a background queue, preserving inode identity.
struct URLSchemeResourceStreamer {
    let chunkSize: Int

    init(chunkSize: Int = 256 * 1024) {
        self.chunkSize = max(1, chunkSize)
    }

    func stream(
        _ resource: URLSchemeResource,
        request: URLRequest,
        responseURL: URL,
        into load: URLSchemeLoad
    ) throws {
        let range = try URLSchemeResourceRange(request: request, size: resource.size)
        guard !load.isCancelled else { return }
        guard load.receive(response(
            for: responseURL,
            resource: resource,
            range: range
        )) else { return }

        switch resource.storage {
        case let .data(data):
            try stream(data, range: range, into: load)
        case let .file(fileHandle):
            try stream(fileHandle, range: range, into: load)
        }
    }

    private func stream(
        _ data: Data,
        range: URLSchemeResourceRange,
        into load: URLSchemeLoad
    ) throws {
        var offset = range.offset
        let end = range.offset + range.length
        while offset < end {
            guard !load.isCancelled else { return }
            let next = min(offset + chunkSize, end)
            let chunk = offset == 0 && next == data.count ? data : data.subdata(in: offset ..< next)
            guard load.receive(chunk) else { return }
            offset = next
        }
    }

    private func stream(
        _ fileHandle: FileHandle,
        range: URLSchemeResourceRange,
        into load: URLSchemeLoad
    ) throws {
        defer { try? fileHandle.close() }
        try fileHandle.seek(toOffset: UInt64(range.offset))
        var remaining = range.length
        while remaining > 0 {
            guard !load.isCancelled else { return }
            let count = min(chunkSize, remaining)
            guard let data = try fileHandle.read(upToCount: count), !data.isEmpty else { break }
            guard load.receive(data) else { return }
            remaining -= data.count
        }
        guard remaining == 0 else { throw URLError(.cannotDecodeRawData) }
    }

    private func response(
        for url: URL,
        resource: URLSchemeResource,
        range: URLSchemeResourceRange
    ) -> URLResponse {
        let fields: [String: String] = if range.isPartial {
            [
                "Accept-Ranges": "bytes",
                "Content-Length": String(range.length),
                "Content-Range": "bytes \(range.offset)-\(range.offset + range.length - 1)/\(resource.size)",
                "Content-Type": resource.mimeType,
                "X-Content-Type-Options": "nosniff",
            ]
        } else {
            [
                "Accept-Ranges": "bytes",
                "Content-Length": String(resource.size),
                "Content-Type": resource.mimeType,
                "X-Content-Type-Options": "nosniff",
            ]
        }
        return HTTPURLResponse(
            url: url,
            statusCode: range.isPartial ? 206 : 200,
            httpVersion: "HTTP/1.1",
            headerFields: fields
        ) ?? URLResponse(
            url: url,
            mimeType: resource.mimeType,
            expectedContentLength: range.length,
            textEncodingName: nil
        )
    }
}

private struct URLSchemeResourceRange {
    let offset: Int
    let length: Int
    let isPartial: Bool

    init(request: URLRequest, size: Int) throws {
        guard let header = request.value(forHTTPHeaderField: "Range"), !header.isEmpty else {
            offset = 0
            length = size
            isPartial = false
            return
        }
        guard size > 0,
              header.lowercased().hasPrefix("bytes="),
              let range = Self.parse(header.dropFirst("bytes=".count), size: size)
        else { throw URLError(.badServerResponse) }
        offset = range.offset
        length = range.length
        isPartial = true
    }

    private static func parse(_ value: Substring, size: Int) -> (offset: Int, length: Int)? {
        guard !value.contains(",") else { return nil }
        let parts = value.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        if parts[0].isEmpty {
            guard let suffix = Int(parts[1]), suffix > 0 else { return nil }
            let length = min(suffix, size)
            return (max(0, size - length), length)
        }
        guard let start = Int(parts[0]), start >= 0, start < size else { return nil }
        let end = parts[1].isEmpty ? size - 1 : Int(parts[1])
        guard let end, end >= start else { return nil }
        let clampedEnd = min(end, size - 1)
        return (start, clampedEnd - start + 1)
    }
}
