import Darwin
import Foundation

struct PDFReloadRequest {
    enum Outcome {
        case deferred
        case unchanged
        case incompleteWrite
        case corrupted(String)
        case ready(PDFPreparedSource)
    }

    let url: URL
    let knownFingerprint: String
    let rejectedFingerprint: String?
    let password: String?
    let columnSamplePage: Int?
    let memoryBudget: PresentationMemoryBudget
    let memoryPolicy: PDFPreparationMemoryPolicy

    @concurrent
    func prepare() async -> Outcome {
        let candidateFingerprint = FileContentFingerprint.make(for: url)
        if candidateFingerprint == knownFingerprint || candidateFingerprint == rejectedFingerprint {
            return .unchanged
        }
        if candidateFingerprint.hasPrefix("missing|") {
            return .incompleteWrite
        }
        guard hasCompletePDFTrailer() else {
            return .incompleteWrite
        }
        do {
            let source = try await PDFPreparedSource.load(
                url,
                password: password,
                priority: .utility,
                memoryBudget: memoryBudget,
                memoryPolicy: memoryPolicy,
                columnSamplePage: columnSamplePage
            )
            guard source.sourceFingerprint == candidateFingerprint else { return .incompleteWrite }
            return .ready(source)
        } catch PresentationPreparationError.sourceChangedDuringPreparation {
            return .incompleteWrite
        } catch is CancellationError {
            return .deferred
        } catch {
            let current = FileContentFingerprint.make(for: url)
            return current == candidateFingerprint ? .corrupted(candidateFingerprint) : .incompleteWrite
        }
    }

    private func hasCompletePDFTrailer() -> Bool {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        let descriptor = Darwin.open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return false }
        defer { Darwin.close(descriptor) }

        var info = stat()
        guard Darwin.fstat(descriptor, &info) == 0,
              (info.st_mode & UInt16(S_IFMT)) == UInt16(S_IFREG),
              info.st_size >= 32
        else { return false }

        let tailLength = Int(min(info.st_size, 1024))
        let offset = info.st_size - off_t(tailLength)
        var buffer = [UInt8](repeating: 0, count: tailLength)
        let bytesRead = buffer.withUnsafeMutableBytes { raw -> Int in
            guard let base = raw.baseAddress else { return -1 }
            return Darwin.pread(descriptor, base, tailLength, offset)
        }
        guard bytesRead > 0 else { return false }
        let slice = Data(buffer.prefix(bytesRead))
        return slice.range(of: Data("%%EOF".utf8)) != nil
    }
}
