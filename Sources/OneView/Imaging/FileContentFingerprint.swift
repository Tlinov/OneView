import Foundation

/// Единый отпечаток версии файла: канонический путь и не подделываемый обычной
/// записью ctime дополняют размер, inode и точный mtime.
/// На нём стоят кэш декодов RasterPipeline и кэш распарсенных PDF-документов.
enum FileContentFingerprint {
    static func make(for url: URL) -> String {
        let targetURL = url.standardizedFileURL.resolvingSymlinksInPath()
        guard let values = try? targetURL.resourceValues(forKeys: [
            .attributeModificationDateKey,
            .contentModificationDateKey,
            .fileResourceIdentifierKey,
            .fileSizeKey,
            .volumeIdentifierKey,
        ]) else {
            return "missing|\(targetURL.path)"
        }
        return [
            targetURL.path,
            String(describing: values.volumeIdentifier),
            String(describing: values.fileResourceIdentifier),
            String(values.fileSize ?? 0),
            String(values.contentModificationDate?.timeIntervalSince1970 ?? 0),
            String(values.attributeModificationDate?.timeIntervalSince1970 ?? 0),
        ].joined(separator: "|")
    }
}
