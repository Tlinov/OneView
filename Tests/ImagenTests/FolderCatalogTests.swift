import Foundation
@testable import Imagen
import Testing

struct FolderCatalogTests {
    @Test func acceptsSystemSpecialistAndTextFormats() {
        #expect(MediaFormatPolicy.accepts(URL(fileURLWithPath: "/tmp/photo.jpg")))
        #expect(MediaFormatPolicy.accepts(URL(fileURLWithPath: "/tmp/photo.heic")))
        #expect(MediaFormatPolicy.accepts(URL(fileURLWithPath: "/tmp/camera.cr3")))
        #expect(MediaFormatPolicy.accepts(URL(fileURLWithPath: "/tmp/art.psd")))
        #expect(MediaFormatPolicy.accepts(URL(fileURLWithPath: "/tmp/vector.svg")))
        #expect(MediaFormatPolicy.kind(for: URL(fileURLWithPath: "/tmp/vector.svg")) == .image)
        #expect(MediaFormatPolicy.accepts(URL(fileURLWithPath: "/tmp/document.pdf")))
        #expect(MediaFormatPolicy.kind(for: URL(fileURLWithPath: "/tmp/movie.mp4")) == .video)
        #expect(MediaFormatPolicy.accepts(URL(fileURLWithPath: "/tmp/notes.txt")))
        #expect(MediaFormatPolicy.kind(for: URL(fileURLWithPath: "/tmp/readme.md")) == .text(.markdown))
    }

    @Test func buildsNaturallySortedCatalog() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        for name in ["clip.mp4", "photo 10.png", "photo 2.png", "ignore.txt", ".hidden.jpg"] {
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
        #expect(catalog.assets.map(\.name) == ["clip.mp4", "ignore.txt", "photo 2.png", "photo 10.png"])
    }
}
