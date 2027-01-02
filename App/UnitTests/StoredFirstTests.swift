import CineviaControl
import CineviaProtocol
import Foundation
import Testing

extension AppTests {
    /// What is stored shows at once, the server has the last word
    @Suite @MainActor
    final class StoredFirstTests {
        let d = TestDefaults()
        let server: TestServer
        /// Of its own per test: the responses lie in the user's Caches
        let id = "srv-test-" + UUID().uuidString

        init() throws {
            StartupSequence.markCoreReady()
            server = try TestServer()
        }

        deinit {
            server.stop()
            for p in ["", "#pro-a", "#pro-b"] { ResponseDisk(server: id + p).delete() }
        }

        private func title(_ name: String) -> Title {
            Title(id: "tit-1", kind: .movie, identity: Identity(title: name, status: .confirmed), variants: [])
        }
        private func short(_ id: String) -> TitleSummary { TitleSummary(id: id, kind: .movie, title: id, status: .confirmed, available: true) }
        private func connection(child: Bool = false) -> ServerConnection {
            let c = pairedConnection(server, id: id, defaults: d.value)
            c.isChild = { child }
            return c
        }
        private func store(_ name: String, profile: String? = nil) throws {
            let f = ResponseDisk(server: id + (profile.map { "#" + $0 } ?? "")).folder
            try FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
            try JSONEncoder().encode(title(name)).write(to: f.appending(path: "title-tit-1.json"))
        }

        @Test func storedTitleFirstThenTheServers() async throws {
            try store("Old")
            server.on("GET /titles/tit-1", value: title("New"))
            let s = TitleState(id: "tit-1", short: nil), c = connection()
            s.showStored(c)
            #expect(s.title?.identity.title == "Old")
            #expect(s.fromCache)
            await s.loadIfNeeded(c)
            #expect(s.title?.identity.title == "New")
            #expect(!s.fromCache)
        }

        @Test(arguments: [403, 404]) func refusedTitleDisappears(status: Int) async throws {
            try store("Blocked")
            server.fail("GET /titles/tit-1", status)
            let c = connection()
            let s = TitleState(id: "tit-1", short: nil)
            await s.loadIfNeeded(c)
            #expect(s.title == nil)
            #expect(s.message != nil)
            let again = TitleState(id: "tit-1", short: nil)
            again.showStored(c)
            #expect(again.title == nil)
        }

        @Test func childWaitsForTheServer() async throws {
            try store("Blocked")
            server.fail("GET /titles/tit-1", 403)
            let s = TitleState(id: "tit-1", short: nil), c = connection(child: true)
            var seen = false
            let watch = Task { @MainActor in while !Task.isCancelled { seen = seen || s.title != nil; await Task.yield() } }
            await s.loadIfNeeded(c)
            watch.cancel()
            #expect(!seen)
            #expect(s.title == nil)
        }

        @Test func profilesDoNotShareWhatIsStored() throws {
            try store("Of A", profile: "pro-a")
            let c = connection()
            let a = TitleState(id: "tit-1", short: nil, profile: "pro-a"), b = TitleState(id: "tit-1", short: nil, profile: "pro-b")
            a.showStored(c)
            b.showStored(c)
            #expect(a.title != nil)
            #expect(b.title == nil)
        }

        @Test func assumedPositionGivesWayToTheServer() async {
            server.on("GET /titles/tit-1", value: title("New"))
            let s = TitleState(id: "tit-1", short: nil), c = connection()
            s.assume(PlaybackProgress(titleId: "tit-1", position: 600, watched: false, changedAt: "2026-12-31T20:00:00Z"))
            #expect(s.snapshot?.position == 600)
            server.on("GET /progress/tit-1", value: PlaybackProgress(titleId: "tit-1", position: 900, watched: false, changedAt: "2026-12-31T21:00:00Z"))
            await s.loadIfNeeded(c)
            #expect(s.snapshot?.position == 900)
            s.assume(nil)
            #expect(s.snapshot?.position == 900)
        }

        @Test func recentlyAddedIsThereAtTheNextLaunch() async {
            server.on("GET /titles", ["items": .list([short("tit-1"), short("tit-2")].map { try! JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode($0)) })])
            let c = connection()
            let first = NewItemsList()
            await first.load(c, profile: "pro-a")
            #expect(first.items.map(\.titleID) == ["tit-1", "tit-2"])
            let next = NewItemsList(), other = NewItemsList()
            #expect(await eventually { next.showStored(c, profile: "pro-a"); return !next.items.isEmpty })
            #expect(next.items == first.items)
            #expect(!next.loaded)
            other.showStored(c, profile: "pro-b")
            #expect(other.items.isEmpty)
        }

        @Test func discardedPosterIsNotShownUnasked() async {
            let p = PosterDiskCache(server: id, title: "tit-1")
            await p.writeFile(Data([1]), etag: "e", fresh: -5)
            var c = await p.readFile()
            #expect(c?.fresh == false && c?.invalid == false)
            await p.invalidate()
            c = await p.readFile()
            #expect(c?.invalid == true && c?.etag == "e")
            try? FileManager.default.removeItem(at: p.file.deletingLastPathComponent())
        }
    }
}
