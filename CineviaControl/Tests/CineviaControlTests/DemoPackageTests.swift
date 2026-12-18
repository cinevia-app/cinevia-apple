import ExampleCatalog
import Foundation
import Testing

/// The App Review demo (App/Demo, scripts/demo-package.py) must load with the example server's loaders, exactly as
/// DemoMode.startServer does in the app: test media by `<name>.expected.json`, every title with its medium, English
/// metadata for every title. A file name or key the server renamed would otherwise only show up in the running app.
@Suite("Demo package (App Review)")
struct DemoPackageTests {
    static let folder = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("App/Demo")

    @Test func loadsLikeTheApp() throws {
        let testMedia = try TestMedia.load(folder: Self.folder.appendingPathComponent("test_media").path)
        #expect(testMedia.count == 3)
        let demo = try Demo.load(folder: Self.folder.path, testMedia: testMedia)
        #expect(demo.title.count == 18)
        #expect(demo.title.contains { $0.id == "tit-2001" })
        #expect(demo.title.allSatisfy { $0.metadataEn != nil }, "title without English metadata")
        #expect(demo.title.contains { $0.kind == .episode })
    }

    @Test func noStaleFiles() throws {
        let names = try FileManager.default.contentsOfDirectory(atPath: Self.folder.appendingPathComponent("test_media").path)
        #expect(names.allSatisfy { $0.hasSuffix(".mkv") || $0.hasSuffix(".expected.json") }, "\(names.sorted())")
    }
}
