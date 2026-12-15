import Darwin
import Foundation

enum RasterBandError: Error {
    case unavailable
}

/// A single regular file held across all positional reads. A truncated file
/// causes a short read instead of a fault on a memory-mapped page.
final class RasterBandFile: Sendable {
    private let descriptor: Int32
    let count: Int

    init(_ request: RasterDecodeRequest) throws {
        let path = request.url.standardizedFileURL.resolvingSymlinksInPath().path
        let file = Darwin.open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW)
        guard file >= 0 else { throw RasterBandError.unavailable }
        guard let identity = FileStatIdentity.read(fileDescriptor: file),
              identity.isRegularFile, identity.size > 0,
              identity.fingerprint(path: path) == request.expectedFingerprint
        else {
            Darwin.close(file)
            throw RasterBandError.unavailable
        }
        descriptor = file
        count = identity.size
    }

    deinit { Darwin.close(descriptor) }

    func read(_ range: Range<Int>, into buffer: UnsafeMutableRawPointer) throws {
        guard !range.isEmpty, range.lowerBound >= 0, range.upperBound <= count,
              pread(descriptor, buffer, range.count, off_t(range.lowerBound)) == range.count
        else { throw RasterBandError.unavailable }
    }

    func bytes(_ offset: Int, _ length: Int) throws -> Data {
        guard length > 0, length <= 1024 * 1024 else { throw RasterBandError.unavailable }
        var data = Data(count: length)
        try data.withUnsafeMutableBytes { raw in
            guard let start = raw.baseAddress else { throw RasterBandError.unavailable }
            try read(offset ..< offset + length, into: start)
        }
        return data
    }
}

extension Data {
    /// Used only on fixed-width fields in fully read headers and tables.
    func rasterWord(_ index: Int, wide: Bool = false, littleEndian: Bool = false) -> Int {
        withUnsafeBytes { bytes in
            if wide {
                let value = bytes.loadUnaligned(fromByteOffset: index, as: UInt32.self)
                return Int(littleEndian ? value.littleEndian : value.bigEndian)
            }
            let value = bytes.loadUnaligned(fromByteOffset: index, as: UInt16.self)
            return Int(littleEndian ? value.littleEndian : value.bigEndian)
        }
    }

    mutating func appendRasterWord(_ value: Int, wide: Bool = false) {
        if wide { appendRasterWord(value >> 16) }
        append(UInt8(truncatingIfNeeded: value >> 8))
        append(UInt8(truncatingIfNeeded: value))
    }
}
