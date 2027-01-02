import Foundation
import Testing

@Suite struct TopShelfSnapshotTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "topshelf-" + UUID().uuidString, directoryHint: .isDirectory)

    private func entry(_ id: String, _ image: String?) -> TopShelfSnapshot.Entry {
        .init(titleID: id, title: id, image: image, play: "cinevia://play/\(id)", show: "cinevia://title/\(id)")
    }

    private var files: [String] { (try? FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()) ?? [] }

    private func write() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for n in ["a.jpg", "b.jpg", "c.jpg"] { try Data("x".utf8).write(to: folder.appending(path: n)) }
        try TopShelfSnapshot(heading: "Continue Watching", server: "A", created: Date(), items: [entry("tit-1", "a.jpg")],
                             watchlistHeading: "Watchlist", watchlist: [entry("tit-2", "b.jpg")]).writeFile(to: folder)
    }

    // TOP-007
    @Test func keepsWatchlistPosters() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try write()
        #expect(files == ["a.jpg", "b.jpg", TopShelfSnapshot.fileName])
    }

    // TOP-011
    @Test func clearedWithoutServer() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try write()
        TopShelfSnapshot.clear(folder)
        #expect(files.isEmpty)
        #expect(TopShelfSnapshot.readInto(folder) == nil)
        TopShelfSnapshot.clear(folder)
    }
}
