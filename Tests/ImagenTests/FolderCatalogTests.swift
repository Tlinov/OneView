import Foundation
@testable import Imagen
import Testing

struct FolderCatalogTests {
    @Test func acceptsSystemAndSpecialistImageFormats() {
        #expect(ImageFormatPolicy.accepts(URL(fileURLWithPath: "/tmp/photo.jpg")))
        #expect(ImageFormatPolicy.accepts(URL(fileURLWithPath: "/tmp/photo.heic")))
        #expect(ImageFormatPolicy.accepts(URL(fileURLWithPath: "/tmp/camera.cr3")))
        #expect(ImageFormatPolicy.accepts(URL(fileURLWithPath: "/tmp/art.psd")))
        #expect(ImageFormatPolicy.accepts(URL(fileURLWithPath: "/tmp/vector.svg")))
        #expect(ImageFormatPolicy.accepts(URL(fileURLWithPath: "/tmp/document.pdf")))
        #expect(!ImageFormatPolicy.accepts(URL(fileURLWithPath: "/tmp/notes.txt")))
    }

    @Test func buildsNaturallySortedCatalog() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        for name in ["photo 10.png", "photo 2.png", "ignore.txt", ".hidden.jpg"] {
            FileManager.default.createFile(
                atPath: directory.appendingPathComponent(name).path,
                contents: Data()
            )
        }
        try FileManager.default.createDirectory(
            at: directory.appendingPathComponent("album.jpg", isDirectory: true),
            withIntermediateDirectories: false
        )

        let selected = directory.appendingPathComponent("photo 2.png")
        let catalog = FolderCatalog(containing: selected)
        #expect(catalog.assets.map(\.name) == ["photo 2.png", "photo 10.png"])
    }
}
