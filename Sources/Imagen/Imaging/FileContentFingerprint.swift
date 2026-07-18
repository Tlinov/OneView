import Foundation

/// Единый отпечаток содержимого файла: путь, время изменения, размер и inode.
/// На нём стоят кэш декодов ImagePipeline и кэш распарсенных PDF-документов.
enum FileContentFingerprint {
    static func make(for url: URL) -> String {
        let targetURL = url.standardizedFileURL.resolvingSymlinksInPath()
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: targetURL.path) else {
            return "missing"
        }
        let modifiedAt = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let size = (attributes[.size] as? NSNumber)?.uint64Value ?? 0
        let fileNumber = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
        return "\(targetURL.path)|\(modifiedAt)|\(size)|\(fileNumber)"
    }
}
