import CineviaControl
import CineviaProtocol
import Foundation
import Testing

extension AppTests {
    @Suite @MainActor
    struct ProgressReporterTests {
        let d = TestDefaults()
        let a: TestServer, b: TestServer

        init() throws {
            a = try TestServer()
            b = try TestServer()
            for s in [a, b] { s.on("PUT /progress/tit-1", value: Self.snapshot("tit-1")); s.on("PUT /progress/tit-2", value: Self.snapshot("tit-2")) }
        }

        private static func snapshot(_ t: String) -> PlaybackProgress {
            PlaybackProgress(titleId: t, position: 600, duration: 6000, watched: false, changedAt: "2026-12-31T10:00:00Z")
        }

        /// A state left over from an earlier run
        private func leftOver(_ titles: [String] = ["tit-1"]) throws {
            var l: [String: ProgressMessage] = [:]
            for (i, t) in titles.enumerated() { l[t] = ProgressMessage(position: 600, duration: 6000, changedAt: "2026-12-31T09:0\(i):00Z") }
            d.value.set(try JSONEncoder().encode(["srv-a": l]), forKey: "progress.pending")
        }

        // NET-001
        @Test func serverErrorKeepsPending() async throws {
            try leftOver()
            let c = pairedConnection(a, defaults: d.value), r = ProgressReporter(defaults: d.value)
            for status in [503, 429, 401] {
                a.fail("PUT /progress/tit-1", status)
                await r.reportLater(c)
                #expect(r.pending("srv-a") == 1, "after \(status)")
                #expect(r.reportedLater == 0)
                #expect(ProgressReporter(defaults: d.value).pending("srv-a") == 1)
            }
            a.on("PUT /progress/tit-1", value: Self.snapshot("tit-1"))
            await r.reportLater(c)
            #expect(r.pendingCount == 0)
            #expect(r.reportedLater == 1)
        }

        /// The server will never take it: not kept forever
        @Test(arguments: [400, 403, 404, 409, 422]) func finalAnswerEndsPending(status: Int) async throws {
            try leftOver()
            let c = pairedConnection(a, defaults: d.value), r = ProgressReporter(defaults: d.value)
            a.on("PUT /progress/tit-1", ["type": "about:blank", "title": "x", "status": .whole(status),
                                          "code": .text(status == 403 ? "title_locked" : status == 404 ? "not_found" : status == 409 ? "progress_stale" : "invalid_request")],
                 status: status)
            await r.reportLater(c)
            #expect(r.pendingCount == 0)
        }

        /// One title the server stumbles over does not hold up the others
        @Test func oneBrokenTitleDoesNotBlockTheOthers() async throws {
            try leftOver(["tit-1", "tit-2"])
            let c = pairedConnection(a, defaults: d.value), r = ProgressReporter(defaults: d.value)
            a.fail("PUT /progress/tit-1", 500)
            await r.reportLater(c)
            #expect(r.pending["srv-a"]?.keys.sorted() == ["tit-1"])
            #expect(r.reportedLater == 1)
        }

        /// A server that was only busy gets the last state soon, not at the next launch
        @Test func triedAgainWhileTheAppRuns() async {
            let c = pairedConnection(a, defaults: d.value), r = ProgressReporter(defaults: d.value, retryAfter: 0.5)
            a.fail("PUT /progress/tit-1", 503)
            var now: ProgressReporter.Status? = .init(title: "tit-1", file: nil, position: 600, duration: 6000, playing: true)
            r.start(server: c, interval: .milliseconds(20)) { now }
            #expect(await eventually { a.requests("PUT /progress/tit-1").count == 1 })
            now = nil
            #expect(await eventually { r.pending("srv-a") == 1 })
            a.on("PUT /progress/tit-1", value: Self.snapshot("tit-1"))
            #expect(await eventually { r.pendingCount == 0 })
        }

        // BIB-031
        @Test(arguments: [false, true]) func lastStateGoesToTheOldServer(removed: Bool) async throws {
            let k = TestKeychain()
            var other = ServerConnection.Registered(address: b.address, name: "srv-b", fingerprint: nil, deviceID: "ger-1")
            other.serverID = "srv-b"
            d.value.set(try JSONEncoder().encode([other]), forKey: "server.more")
            k["token.srv-b"].write(Data("token-srv-b".utf8))
            let c = pairedConnection(a, defaults: d.value, keychain: k), r = ProgressReporter(defaults: d.value)
            var now: ProgressReporter.Status? = .init(title: "tit-1", file: nil, position: 590, duration: 6000, playing: true)
            r.start(server: c, interval: .milliseconds(20)) { now }
            #expect(await eventually { a.requests("PUT /progress/tit-1").count == 1 })
            now?.position = 600
            try await Task.sleep(for: .milliseconds(200))
            // Like AppUI.switchServer and removeServer: playback ends, the server changes in the same moment
            now = nil
            if removed { _ = try c.removeItem("srv-a") } else { _ = try c.switchOver(address: "srv-b") }
            #expect(c.key == "srv-b")
            #expect(await eventually { a.requests("PUT /progress/tit-1").count == 2 })
            try await Task.sleep(for: .milliseconds(300))
            #expect(a.requests("PUT /progress/tit-1").last?.body.contains("\"position\":600") == true)
            #expect(b.requests("PUT /progress/tit-1").isEmpty)
            #expect(r.pendingCount == 0)
        }

        /// Same number on both servers, playing on both one after the other
        @Test func sameNumberOnBothServers() async throws {
            let k = TestKeychain()
            var other = ServerConnection.Registered(address: b.address, name: "srv-b", fingerprint: nil, deviceID: "ger-1")
            other.serverID = "srv-b"
            d.value.set(try JSONEncoder().encode([other]), forKey: "server.more")
            k["token.srv-b"].write(Data("token-srv-b".utf8))
            let c = pairedConnection(a, defaults: d.value, keychain: k), r = ProgressReporter(defaults: d.value)
            var now: ProgressReporter.Status? = .init(title: "tit-1", file: nil, position: 590, duration: 6000, playing: true)
            r.start(server: c, interval: .milliseconds(20)) { now }
            #expect(await eventually { a.requests("PUT /progress/tit-1").count == 1 })
            now?.position = 600
            try await Task.sleep(for: .milliseconds(200))
            // Playback of the other server's title starts before the reporter looked again
            _ = try c.switchOver(address: "srv-b")
            now = .init(title: "tit-1", file: nil, position: 3000, duration: 6000, playing: true, run: 1)
            #expect(await eventually { !b.requests("PUT /progress/tit-1").isEmpty })
            #expect(a.requests("PUT /progress/tit-1").last?.body.contains("\"position\":600") == true)
            #expect(b.requests("PUT /progress/tit-1").allSatisfy { $0.body.contains("\"position\":3000") })
        }

        /// The app switches while the film goes on (control API): it stays with its server
        @Test func runningPlaybackStaysWithItsServer() async throws {
            let k = TestKeychain()
            var other = ServerConnection.Registered(address: b.address, name: "srv-b", fingerprint: nil, deviceID: "ger-1")
            other.serverID = "srv-b"
            d.value.set(try JSONEncoder().encode([other]), forKey: "server.more")
            k["token.srv-b"].write(Data("token-srv-b".utf8))
            let c = pairedConnection(a, defaults: d.value, keychain: k), r = ProgressReporter(defaults: d.value)
            var now: ProgressReporter.Status? = .init(title: "tit-1", file: nil, position: 500, duration: 6000, playing: true)
            r.start(server: c, interval: .milliseconds(20)) { now }
            #expect(await eventually { a.requests("PUT /progress/tit-1").count == 1 })
            _ = try c.switchOver(address: "srv-b")
            now?.position = 600
            #expect(await eventually { a.requests("PUT /progress/tit-1").count == 2 })
            #expect(b.requests("PUT /progress/tit-1").isEmpty)
        }
    }
}
