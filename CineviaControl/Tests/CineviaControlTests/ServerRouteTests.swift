import CineviaMCP
import CineviaProtocol
import Foundation
import Testing
@testable import CineviaControl

@MainActor
func catalog(forValue app: AppMock) -> ControlCatalog {
    let z = AccessGrantList(store: InMemoryStore())
    return ControlCatalog.app(app, accessGrants: z, pairing: Pairing(accessGrants: z), info: {
        ServiceInfo(version: "0.1", mcp: [], api: [], fingerprint: nil, lan: false, bonjour: nil)
    }, controlSettings: { [] })
}

/// Waits (main thread free) until `condition` holds; false after `seconds`.
@MainActor
func waitFor(_ seconds: Double = 5, to condition: () -> Bool) async -> Bool {
    let end = ContinuousClock.now + .milliseconds(Int(seconds * 1000))
    while ContinuousClock.now < end {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return condition()
}

@MainActor
@Suite("Server path", .serialized)
struct ServerRouteTests {
    /// Mock with a paired server (for title_id) and a running server path.
    func structure() async throws -> (MockLibrary, AppMock, DevicePath) {
        let m = try MockLibrary()
        try await m.start()
        let app = AppMock()
        _ = try await app.connectServer(address: m.address, fingerprint: m.fingerprint)
        _ = try await app.pairServer(code: MockLibrary.code)
        let k = catalog(forValue: app)
        let method = DevicePath(app: app) { k }
        method.minimumInterval = .milliseconds(300)
        method.tick = .milliseconds(50)
        method.waitTimes = [0, 1]
        return (m, app, method)
    }

    func account(_ m: MockLibrary, fingerprint: String? = nil) -> DevicePath.Account {
        DevicePath.Account(address: m.address, fingerprint: fingerprint ?? m.fingerprint, token: MockLibrary.deviceToken,
                         deviceID: MockLibrary.deviceID)
    }

    @Test("Pairing with the server: request with capabilities, code, device_id and token; wrong fingerprint fails")
    func pairing() async throws {
        let m = try MockLibrary()
        try await m.start()
        defer { m.stop() }
        let app = AppMock()
        let g = app.device()
        let c = LibraryClient(address: m.address, fingerprint: m.fingerprint)
        let (v, watched) = try await c.requestPairing(PairingRequest(deviceName: g.name, deviceKind: g.kind, platform: g.platform,
                                                                         capabilities: g.capabilities))
        #expect(v.status == .waiting)
        #expect(watched == m.fingerprint)
        #expect(m.pairingRequest?.capabilities == g.capabilities)
        await #expect(throws: ControlError.self) { _ = try await c.confirmPairing(v.id, code: "000000") }
        let r = try await c.confirmPairing(v.id, code: MockLibrary.code)
        #expect(r.deviceId == MockLibrary.deviceID)
        #expect(r.token == MockLibrary.deviceToken)

        let wrong = LibraryClient(address: m.address, fingerprint: String(repeating: "ab", count: 32))
        do {
            _ = try await wrong.sendMessage("POST", "/pairing", body: Data("{}".utf8))
            Issue.record("wrong fingerprint was accepted")
        } catch let f as ControlError {
            #expect(f.code == "fingerprint")
        }
    }

    @Test("Connect: capabilities via PATCH, state right away, a command via the server runs the catalog")
    func commands() async throws {
        let (m, app, method) = try await structure()
        defer { m.stop(); method.stop() }
        method.start(account(m))
        #expect(await waitFor { method.status == .connected && m.connected }, "\(method.status) \(method.lastError ?? "-") sse=\(m.sseRequests) faeh=\(m.capabilities != nil)")
        #expect(m.capabilities == app.device().capabilities)
        #expect(await waitFor { !m.states.isEmpty })
        #expect(m.states.first?.status == .empty)

        let remote = RemoteController(server: m)
        // Start with title, audio language English (track 3) and subtitles German (SRT, track 6, code "ger")
        #expect(await remote.sendMessage(["title_id": "tit-0001", "audio_language": "en", "subtitle_language": "de", "position": 600],
                                 path: "playback") == 202)
        #expect(await waitFor { app.address == "title:tit-0001" && app.subtitles == 6 })
        #expect(app.audio == 3)
        #expect(app.position == 600)
        #expect(await waitFor { m.states.last?.status == .playing && m.states.last?.subtitleTrack == 6 })

        #expect(await remote.sendMessage(["command": "pause"]) == 202)
        #expect(await waitFor { m.states.last?.status == .paused })
        #expect(app.status == .paused)
        #expect(await remote.sendMessage(["command": "chapters", "chapters": 3]) == 202)
        #expect(await waitFor { m.states.last?.position == 1200 })
        #expect(method.lastError == nil, "\(method.lastError ?? "")")

        // Domain error: the audio track does not exist; the app reports it, the connection stays
        #expect(await remote.sendMessage(["command": "audio_track", "track": 99]) == 202)
        #expect(await waitFor { method.lastError?.contains("Audio track") == true })
        #expect(method.status == .connected)
    }

    @Test("Announced restart: server. events come from the same stream (filter with server.), commands keep working")
    func serverEvents() async throws {
        let (m, app, method) = try await structure()
        defer { method.stop(); m.stop() }
        var watched: [SSEEvent] = []
        method.serverEvent = { watched.append($0) }
        method.start(account(m))
        #expect(await waitFor { method.status == .connected })
        // The filter adds server. (otherwise the announcement would not arrive on a filtered stream)
        let address = m.sseAddress?.removingPercentEncoding ?? ""
        #expect(address.contains("device.command") && address.contains("server.") && address.contains("match.changed"), "\(address)")
        m.serverEvent("server.restart_announced",
                         ["seconds": 30, "scheduled_at": "2026-11-11T20:15:30Z", "reason": "update", "version": "0.3.1"])
        #expect(await waitFor { watched.count == 1 })
        #expect(watched.first?.type == "server.restart_announced")
        let w = try JSONValue.readInto(Data((watched.first?.data ?? "{}").utf8))
        #expect(w["data"]?["seconds"]?.whole == 30)
        #expect(w["data"]?["version"]?.text == "0.3.1")
        m.serverEvent("server.restart_canceled", ["reason": "install_failed"])
        #expect(await waitFor { watched.count == 2 })
        #expect(watched.last?.type == "server.restart_canceled")
        // A server event is not a command; commands run as before afterwards
        #expect(method.lastCommand == nil)
        #expect(await RemoteController(server: m).sendMessage(["command": "pause"]) == 202)
        #expect(await waitFor { app.state().status == .paused || method.lastCommand != nil })
    }

    @Test("State at most once per minimum interval, status changes right away")
    func throttling() async throws {
        let (m, app, method) = try await structure()
        defer { m.stop(); method.stop() }
        _ = try await app.start(PlaybackRequest(source: .address("http://x/film.mkv")))
        method.minimumInterval = .seconds(1)
        method.start(account(m))
        #expect(await waitFor { method.status == .connected && !m.states.isEmpty })
        try await Task.sleep(for: .milliseconds(1100))
        let before = m.states.count
        // For 2 s a new position every 50 ms: at most 2 to 3 messages. Under load the 40 sleeps take longer (GitHub
        // runner: test 7.7 s instead of 3.4 s, 6 messages); the throttle allows one per started second, so the measured
        // duration counts
        let beginning = ContinuousClock.now
        for i in 0..<40 {
            app.position = Double(i)
            try await Task.sleep(for: .milliseconds(50))
        }
        let duration = ContinuousClock.now - beginning
        let positionMessages = m.states.count - before
        let atMost = max(3, Int((duration / .seconds(1)).rounded(.up)) + 1)
        #expect(positionMessages >= 1 && positionMessages <= atMost,
                "\(positionMessages) messages in \(duration) (at most \(atMost))")
        // Status change shortly after a message: still comes right away
        let n = m.states.count
        app.status = .paused
        #expect(await waitFor(0.5) { m.states.count > n && m.states.last?.status == .paused })
    }

    @Test("Pause (background): last state, connection closed, server answers 409; restart with Last-Event-ID")
    func pauseControl() async throws {
        let (m, app, method) = try await structure()
        defer { m.stop(); method.stop() }
        method.start(account(m))
        #expect(await waitFor { method.status == .connected && m.connected })
        let remote = RemoteController(server: m)
        _ = try await app.start(PlaybackRequest(source: .address("http://x/film.mkv")))
        #expect(await remote.sendMessage(["command": "pause"]) == 202)
        #expect(await waitFor { app.status == .paused })

        let n = m.states.count
        await method.pauseControl("background")
        #expect(method.status == .paused("background"))
        #expect(m.states.count > n)
        #expect(await waitFor { !m.connected })
        #expect(await remote.sendMessage(["command": "next"]) == 409)

        method.start(account(m))
        #expect(await waitFor { method.status == .connected && m.connected })
        #expect(m.lastEventIDHeader != nil)
        #expect(await remote.sendMessage(["command": "next"]) == 202)
        #expect(await waitFor { app.status == .playing })
    }

    @Test("Server disconnects: new attempt; token revoked: rejected, no further attempt")
    func reconnect() async throws {
        let (m, _, method) = try await structure()
        defer { m.stop(); method.stop() }
        method.start(account(m))
        #expect(await waitFor { method.status == .connected })
        m.cutStream()
        #expect(await waitFor { m.sseRequests >= 2 && method.status == .connected })

        m.locked = true
        m.cutStream()
        #expect(await waitFor {
            if case .rejected = method.status { return true }
            return false
        })
        let requests = m.sseRequests
        try await Task.sleep(for: .milliseconds(1500))
        #expect(m.sseRequests == requests)
        #expect(!method.running)
    }

    @Test("Server without /devices routes (like the Pi): SSE stays open, error visible, not rejected")
    func withoutDeviceRoutes() async throws {
        let (m, _, method) = try await structure()
        defer { m.stop(); method.stop() }
        m.withoutDeviceRoutes = true
        method.start(account(m))
        #expect(await waitFor { method.status == .connected && m.connected })
        #expect(m.capabilities == nil)
        #expect(m.states.isEmpty)
        #expect(await waitFor { method.lastError?.contains("Unknown path") == true })
        try await Task.sleep(for: .milliseconds(400))
        #expect(method.status == .connected)
    }

    @Test("Wrong fingerprint: no connection")
    func pinner() async throws {
        let (m, _, method) = try await structure()
        defer { m.stop(); method.stop() }
        method.start(account(m, fingerprint: String(repeating: "0", count: 64)))
        #expect(await waitFor {
            if case .waiting = method.status { return true }
            return false
        })
        #expect(!m.connected)
        #expect(m.states.isEmpty)
    }
}

@Suite("SSE and language")
struct SSEAndLanguageTests {
    @Test("SSE lines per WHATWG: comment, multi-line data, id, event, empty line ends the event")
    func sse() {
        var l = SSEReader()
        var e: [SSEEvent] = []
        for z in [": alive", "", "id: 7", "event: device.command", "data: {\"a\":", "data: 1}", "", "data:x", ""] {
            if let x = l.line(z) { e.append(x) }
        }
        #expect(e == [SSEEvent(id: "7", type: "device.command", data: "{\"a\":\n1}"), SSEEvent(id: nil, type: "message", data: "x")])
    }

    @Test("Language codes: de, deu, ger, de-AT equal; undetermined never")
    func language() {
        #expect(Language.equal("ger", "de"))
        #expect(Language.equal("deu", "de-AT"))
        #expect(Language.equal("fre", "fra"))
        #expect(Language.equal("eng", "en_US"))
        #expect(!Language.equal("eng", "de"))
        #expect(!Language.equal("und", "und"))
    }
}

@MainActor
@Suite("Audio, subtitles, smoothing")
struct TrackToolTests {
    func call(_ app: AppMock, _ name: String, _ a: JSONValue) async throws -> ToolResult {
        let w = try #require(catalog(forValue: app).tool(name))
        let z = try AccessGrantList(store: InMemoryStore()).new(name: "t", role: .control, validFor: nil, origin: "start", token: "t").0
        return try await Caller.$current.withValue(Caller(access: z, address: nil, method: "test")) { try await w.runFrom(a) }
    }

    func errorCode(_ app: AppMock, _ name: String, _ a: JSONValue) async -> String? {
        do {
            _ = try await call(app, name, a)
            return nil
        } catch let f as ToolError {
            return f.data?["code"]?.text ?? f.message
        } catch {
            return "\(error)"
        }
    }

    @Test("update channel: nothing built in, fingerprint settable and resettable per device, server without channel")
    func channelDefault() async throws {
        let app = AppMock()
        var o = try await call(app, "get_update_channel", [:]).structure?.object ?? [:]
        #expect(o["default"] == .null && o["fingerprint_fixed"] == .null)
        #expect(o["fingerprint_source"]?.text == "missing" && o["fingerprint"] == .null)
        #expect(await errorCode(app, "set_update_channel", ["fingerprint": "too-short"]) == "invalid_request")
        #expect(await errorCode(app, "set_update_channel", ["confirm_on_server": true]) == "no_update")
        let f = Data(repeating: 7, count: 32).base64EncodedString()
        o = try await call(app, "set_update_channel", ["fingerprint": .text(f)]).structure?.object ?? [:]
        #expect(o["fingerprint"]?.text == f && o["fingerprint_source"]?.text == "set")
        o = try await call(app, "set_update_channel", ["reset": true]).structure?.object ?? [:]
        #expect(o["fingerprint_source"]?.text == "missing" && o["fingerprint"] == .null)
    }

    @Test("set_frame_edges: save keeps the overscan compensation, turning off discards unsaved changes, reset clears")
    func frameEdgesCompensation() async throws {
        let app = AppMock()
        func o(_ e: ToolResult) -> [String: JSONValue] { e.structure?.object ?? [:] }
        var b = o(try await call(app, "get_frame_edges", [:]))
        #expect(b["compensation_saved"]?.bool == false && b["unsaved"]?.bool == false)
        // Turning on and values in one request: the values apply (turning on first)
        b = o(try await call(app, "set_frame_edges", ["active": true, "size": 96, "offset_x": 8]))
        #expect(b["size"]?.number == 96 && b["unsaved"]?.bool == true && b["effective"]?.object?["size"]?.number == 96)
        b = o(try await call(app, "set_frame_edges", ["save": true]))
        #expect(b["compensation_saved"]?.bool == true && b["unsaved"]?.bool == false)
        #expect(b["saved"]?.object?["size"]?.number == 96 && b["saved"]?.object?["offset_x"]?.number == 8)
        // Changed, not saved, turned off: back to the saved compensation, which keeps applying
        _ = try await call(app, "set_frame_edges", ["size": 120])
        let t = try await call(app, "set_frame_edges", ["active": false])
        b = o(t)
        #expect(b["active"]?.bool == false && b["size"]?.number == 96 && b["effective"]?.object?["size"]?.number == 96)
        #expect(t.text.contains("compensation saved"))
        // Save and turn off in one request: saved before turning off
        b = o(try await call(app, "set_frame_edges", ["active": false, "size": 97, "save": true]))
        #expect(b["saved"]?.object?["size"]?.number == 97)
        // Reset: default, nothing saved
        b = o(try await call(app, "set_frame_edges", ["reset": true]))
        #expect(b["compensation_saved"]?.bool == false && b["size"]?.number == 100
                && b["saved"]?.object?["standard"]?.bool == true && b["modified"]?.bool == false)
    }

    @Test("select_audio_track: by language (DTS French), by number; TrueHD without core not playable")
    func audioTrack() async throws {
        let app = AppMock()
        _ = try await app.start(PlaybackRequest(source: .address("http://x/film.mkv")))
        let e = try await call(app, "select_audio_track", ["language": "fr"])
        #expect(e.structure?["track"]?["codec"]?.text == "DTS")
        #expect(app.audio == 4)
        _ = try await call(app, "select_audio_track", ["track": 3])
        #expect(app.audio == 3)
        #expect(await errorCode(app, "select_audio_track", ["language": "ja"]) == "not_supported")
        #expect(await errorCode(app, "select_audio_track", ["track": 5]) == "not_supported")
        #expect(await errorCode(app, "select_audio_track", ["language": "it"]) == "not_found")
        #expect(await errorCode(app, "select_audio_track", ["track": 6]) == "invalid_request")
    }

    @Test("select_subtitles: SRT by language, PGS not playable, off")
    func subtitles() async throws {
        let app = AppMock()
        _ = try await app.start(PlaybackRequest(source: .address("http://x/film.mkv")))
        let e = try await call(app, "select_subtitles", ["language": "deu"])
        #expect(e.structure?["track"]?["number"]?.whole == 6)
        #expect(app.subtitles == 6)
        #expect(await errorCode(app, "select_subtitles", ["track": 7]) == "not_supported")
        let off = try await call(app, "select_subtitles", ["off": true])
        #expect(off.structure?["track"] == .null)
        #expect(app.subtitles == nil)
    }

    @Test("select_subtitles: subtitle files (track from 10001) with source, SDH, file; language without forced ones")
    func subtitleFiles() async throws {
        let app = AppMock()
        _ = try await app.start(PlaybackRequest(source: .address("http://x/film.mkv")))
        let list = try await call(app, "list_tracks", [:])
        let file = try #require(list.structure?["tracks"]?.list?.first { $0["number"]?.whole == 10001 })
        #expect(file["source"]?.text == "file" && file["sdh"]?.bool == true && file["file"]?.text == "Example (2024).en.sdh.srt")
        // English: PGS 7 not playable, so the file
        let e = try await call(app, "select_subtitles", ["language": "en"])
        #expect(e.structure?["track"]?["number"]?.whole == 10001)
        #expect(e.structure?["track"]?["source"]?.text == "file")
        #expect(app.subtitles == 10001)
        // German: the embedded one before the forced file; the forced one by number
        #expect(try await call(app, "select_subtitles", ["language": "de"]).structure?["track"]?["number"]?.whole == 6)
        let f = try await call(app, "select_subtitles", ["track": 10002])
        #expect(f.structure?["track"]?["forced"]?.bool == true)
        #expect(app.subtitles == 10002)
    }

    @Test("smoothing: get, set, unavailable mode")
    func smoothing() async throws {
        let app = AppMock()
        let g = try await call(app, "get_smoothing", [:])
        #expect(g.structure?["available"]?.list?.count == 2)
        // Default is automatic, with probe
        #expect(g.structure?["mode"]?.text == "automatic")
        #expect(g.structure?["probe"]?.list?.first?["class"]?.text == "1080p")
        let s = try await call(app, "set_smoothing", ["mode": "low_latency"])
        #expect(s.structure?["mode"]?.text == "low_latency")
        #expect(await errorCode(app, "set_smoothing", ["mode": "high_quality"]) == "not_supported")
        #expect(await errorCode(app, "set_smoothing", ["mode": "turbo"]) != nil)
        let z = try await call(app, "set_smoothing", ["mode": "automatic"])
        #expect(z.structure?["mode"]?.text == "automatic" && z.structure?["automatic"]?.bool == true)
    }

    @Test("toggle_smoothing: without playback nothing_playing, otherwise A/B back and forth with overlay")
    func toggleSmoothing() async throws {
        let app = AppMock()
        #expect(await errorCode(app, "toggle_smoothing", [:]) == "nothing_playing")
        app.address = "http://127.0.0.1:1/film.mkv"
        let off = try await call(app, "toggle_smoothing", [:])
        #expect(off.structure?["off"]?.bool == true)
        #expect(off.structure?["overlay"]?.text?.contains("OFF") == true)
        #expect(off.structure?["processor_ms"] != nil && off.structure?["switch_count"]?.whole == 1)
        let on = try await call(app, "toggle_smoothing", [:])
        #expect(on.structure?["off"]?.bool == false && on.structure?["switch_count"]?.whole == 2)
    }

    @Test("Policy: new tools need control or read")
    func scroll() {
        let k = catalog(forValue: AppMock())
        for n in ["select_audio_track", "select_subtitles", "set_smoothing", "toggle_smoothing"] {
            #expect(k.tool(n)?.level == .interaction)
            #expect(k.tool(n)?.role == .control)
        }
        #expect(k.tool("get_smoothing")?.role == .read)
    }
}

@MainActor
@Suite("View: drive the library")
struct ViewLibraryTests {
    let t = TrackToolTests()

    func viewNode(_ app: AppMock, _ a: JSONValue) async throws -> JSONValue {
        try #require(try await t.call(app, "navigate", a).structure)
    }

    @Test("Library: list with ids, search, selection, focus, open title, back, play")
    func library() async throws {
        let app = AppMock()
        #expect(await t.errorCode(app, "navigate", ["screen": "library"]) == "no_server")
        _ = try await app.connectServer(address: "https://server:48443", fingerprint: nil)
        _ = try await app.pairServer(code: "123456")

        var v = try await viewNode(app, ["screen": "library"])
        #expect(v["screen"]?.text == "library")
        #expect(v["path"] == ["selection", "library"])
        let ids = v["elements"]?.list?.compactMap { $0["id"]?.text } ?? []
        #expect(ids.contains("title:tit-1") && ids.contains("title:tit-3") && ids.contains("search"))

        v = try await viewNode(app, ["search": "ali", "select": "title:tit-1"])
        #expect(v["search"]?.text == "ali")
        #expect(v["elements"]?.list?.filter { $0["kind"]?.text == "entry" }.count == 1)
        #expect(v["selection"]?.text == "title:tit-1" && v["focus"]?.text == "title:tit-1")
        #expect(await t.errorCode(app, "navigate", ["focus": "title:tit-2"]) == "invalid_request")

        v = try await viewNode(app, ["activate": "title:tit-1"])
        #expect(v["screen"]?.text == "title" && v["title"]?.text == "Alien Covenant")
        v = try await viewNode(app, ["screen": "back"])
        #expect(v["screen"]?.text == "library")

        v = try await viewNode(app, ["title_id": "tit-2", "activate": "play:dat-tit-2"])
        #expect(v["screen"]?.text == "playback")
        #expect(app.address == "title:tit-2")
    }
}

@Suite("Cancelled request")
struct CancellationTests {
    /// Search while typing: new input cancels the old request. That is not a connection error; the server must not count as
    /// disconnected afterwards (otherwise the library would show "server not reachable" and probe).
    @Test("Cancelling throws CancellationError and reports no connection error")
    func isCancellation() async throws {
        let m = try MockLibrary()
        try await m.start()
        let c = LibraryClient(address: m.address, fingerprint: m.fingerprint)
        let t = Task { try await c.sendMessage("GET", "/titles") }
        t.cancel()
        do {
            _ = try await t.value
        } catch {
            #expect(error is CancellationError, "\(error)")
        }
        #expect(ServerReachability.shared.isDisconnected(m.address) == false)
    }
}
