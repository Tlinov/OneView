import Foundation

struct ImageAsset: Identifiable, Equatable {
    let url: URL
    let fileSize: Int64?
    let modifiedAt: Date?

    var id: URL {
        url
    }

    var name: String {
        url.lastPathComponent
    }

    init(url: URL) {
        self.url = url
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        fileSize = values?.fileSize.map(Int64.init)
        modifiedAt = values?.contentModificationDate
    }

    init(url: URL, fileSize: Int64?, modifiedAt: Date?) {
        self.url = url
        self.fileSize = fileSize
        self.modifiedAt = modifiedAt
    }
}
