import CineviaMCP
import CineviaProtocol
import Foundation
import Testing
@testable import CineviaControl

/// Responses of a server 1.0 (`/api/v1`, German names), recorded by the server repository before the rename
/// (Dependencies/cinevia/Tests/CineviaServerTests/Golden/v1-legacy.json). Placeholders become plausible values.
private func golden() throws -> [(request: String, status: Int, body: JSONValue)] {
    let url = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../Dependencies/cinevia/Tests/CineviaServerTests/Golden/v1-legacy.json")
    var text = try String(contentsOf: url, encoding: .utf8)
    text = text.replacingOccurrences(of: "\"<number>\"", with: "1")
        .replacingOccurrences(of: "\"<time>\"", with: "\"2026-12-18T10:00:00Z\"")
    guard case .list(let l) = try JSONValue.readInto(Data(text.utf8)) else { return [] }
    return l.compactMap { e in
        guard let r = e["request"]?.text, let s = e["status"]?.whole else { return nil }
        return (r, s, e["body"] ?? .null)
    }
}

@Suite("Protocol v1 (servers before 2.0.0)")
struct LegacyV1Tests {
    @Test("DVD title names of a server 1.0 (titel-<n>) read like v2 (title-<n>)")
    func dvdTitleNames() {
        #expect(LegacyV1.dvdTitleName("titel-3") == "title-3")
        #expect(LegacyV1.dvdTitleName("title-3") == "title-3")
        #expect(LegacyV1.dvdTitleName("00800.mpls") == "00800.mpls")
    }

    @Test("Paths: v2 segments, query keys and values to v1 and back")
    func paths() {
        #expect(LegacyV1.v1Path("/titles/tit-1/variants") == "/titel/tit-1/fassungen")
        #expect(LegacyV1.v1Path("/lists/watchlist") == "/listen/merkliste")
        #expect(LegacyV1.v1Path("/files/dat-1/offset") == "/dateien/dat-1/versatz")
        #expect(LegacyV1.v1Path("/titles?search=gro&sort=-name") == "/titel?suche=gro&sortierung=-name")
        #expect(LegacyV1.wirePath("/api/v2/progress/tit-1") == "/api/v1/fortschritt/tit-1")
        #expect(LegacyV1.wirePath("https://other/api/v2/x") == "https://other/api/v2/x")
        #expect(LegacyV1.v2Path("/titel/tit-1/fassungen") == "/titles/tit-1/variants")
        #expect(LegacyV1.v1Path("/health") == "/gesundheit")
    }

    @Test("Every request of the recorded server 1.0 maps to v2 and back to the same v1 path")
    func goldenPaths() throws {
        let g = try golden()
        #expect(g.count > 40)
        for (request, _, _) in g where !request.hasPrefix("MCP") {
            let path = String(request.split(separator: " ")[1])
            let v2 = LegacyV1.v2Path(String(path.dropFirst(LegacyV1.v1Prefix.count)))
            #expect(!v2.contains("titel") && !v2.contains("dateien"), "\(request) -> \(v2)")
            #expect(LegacyV1.v1Prefix + LegacyV1.v1Path(v2) == path, "\(request) -> \(v2)")
        }
    }

    /// v1 responses of the recording, translated, decode into the protocol's v2 types (what the app reads)
    @Test("Responses of the recorded server 1.0 decode as v2 types after translation")
    func goldenResponses() throws {
        let types: [String: (Data) throws -> Any] = [
            "GET /api/v1/server": { try JSONDecoder().decode(ServerDetails.self, from: $0) },
            "GET /api/v1/ich": { try JSONDecoder().decode(Me.self, from: $0) },
            "GET /api/v1/profile": { try JSONDecoder().decode(Listing<Profile>.self, from: $0) },
            "GET /api/v1/titel": { try JSONDecoder().decode(SearchResult.self, from: $0) },
            "GET /api/v1/titel/{big}": { try JSONDecoder().decode(Title.self, from: $0) },
            "GET /api/v1/dateien/{file:big}": { try JSONDecoder().decode(File.self, from: $0) },
            "GET /api/v1/dateien/{file:small}/versatz": { try JSONDecoder().decode(Offset.self, from: $0) },
            "GET /api/v1/quellen/qu-quelle": { try JSONDecoder().decode(Source.self, from: $0) },
            "GET /api/v1/quellen/qu-quelle/inhalt": { try JSONDecoder().decode(SourceContent.self, from: $0) },
            "GET /api/v1/quellen/qu-quelle/befunde": { try JSONDecoder().decode(SourceFindings.self, from: $0) },
            "GET /api/v1/genres": { try JSONDecoder().decode(GenreList.self, from: $0) },
            "GET /api/v1/serien": { try JSONDecoder().decode(SeriesList.self, from: $0) },
            "GET /api/v1/einstellungen": { try JSONDecoder().decode(ServerSettings.self, from: $0) },
            "GET /api/v1/auftraege": { try JSONDecoder().decode(Listing<Job>.self, from: $0) },
            "GET /api/v1/auftraege/uebersicht": { try JSONDecoder().decode(JobOverview.self, from: $0) },
            "GET /api/v1/fortschritt": { try JSONDecoder().decode(Listing<PlaybackProgress>.self, from: $0) },
            "GET /api/v1/fortschritt/{small}": { try JSONDecoder().decode(PlaybackProgress.self, from: $0) },
            "GET /api/v1/pruefen": { try JSONDecoder().decode(ReviewList.self, from: $0) },
            "GET /api/v1/aktualisierung": { try JSONDecoder().decode(Update.self, from: $0) },
        ]
        var decoded = Set<String>()
        for (request, status, body) in try golden() {
            let w = LegacyV1.responseBody(body.data())
            if status >= 400 {
                // Problem: the code arrives in v2 (English) names
                let p = try JSONDecoder().decode(Problem.self, from: w)
                #expect(ErrorCode.known.contains(p.code) || p.code.rawValue == "server_error", "\(request): \(p.code.rawValue)")
                continue
            }
            guard let decode = types[request], !decoded.contains(request) else { continue }
            do { _ = try decode(w); decoded.insert(request) } catch { Issue.record("\(request): \(error)") }
        }
        #expect(decoded.count == types.count, "\(Set(types.keys).subtracting(decoded))")
        // Permissions come as v2 values (lesen -> read)
        let me = try golden().first { $0.request == "GET /api/v1/ich" }?.body ?? .null
        let m = try JSONDecoder().decode(Me.self, from: LegacyV1.responseBody(me.data()))
        #expect(m.permissions.contains(.read))
    }

    @Test("Request bodies: v2 names to v1 (progress, negotiation); free text such as a title stays")
    func requestBodies() throws {
        let body: JSONValue = ["position": 12.5, "watched": false, "changed_at": "2026-12-18T10:00:00Z"]
        let v1 = try JSONValue.readInto(LegacyV1.requestBody(body.data()))
        #expect(v1["gesehen"]?.bool == false && v1["geaendert_am"] != nil && v1["position"] != nil, "\(v1)")
        let identity: JSONValue = ["title": "Series", "kind": "movie", "year": 1999]
        let i = try JSONValue.readInto(LegacyV1.requestBody(identity.data()))
        #expect(i["titel"]?.text == "Series" && i["art"]?.text == "film" && i["jahr"]?.whole == 1999, "\(i)")
    }

    @Test("Addresses outside the client (stream, offer, poster) follow the server's version")
    func addresses() {
        let a = "https://127.0.0.1:45999"
        ServerProtocol.shared.set(a, .v1)
        defer { ServerProtocol.shared.forget(a) }
        #expect(ServerProtocol.shared.url("/api/v2/files/dat-1/stream?location=loc-2", address: a)?.absoluteString
                == "https://127.0.0.1:45999/api/v1/dateien/dat-1/stream?\(LegacyV1.wireName("location"))=loc-2")
        #expect(ServerProtocol.shared.url("/api/v2/titles/tit-1/images/poster?width=300", address: a)?.path == "/api/v1/titel/tit-1/bilder/poster")
        // Another host stays untouched
        #expect(ServerProtocol.shared.url("https://cdn.example/api/v2/x", address: a)?.absoluteString == "https://cdn.example/api/v2/x")
        ServerProtocol.shared.set(a, .v2)
        #expect(ServerProtocol.shared.url("/api/v2/files/dat-1/stream", address: a)?.path == "/api/v2/files/dat-1/stream")
    }
}

/// Both ways against the mock: a server 2.0 (`/api/v2`) and a server 1.0 (`/api/v1` only).
@MainActor
@Suite("Server 1.0 and 2.0: the client tries v2, falls back to v1", .serialized)
struct LegacyV1FallbackTests {
    @Test("Detection and pairing", arguments: [false, true])
    func pairing(v1: Bool) async throws {
        let m = try MockLibrary()
        m.v1Only = v1
        try await m.start()
        defer { m.stop(); ServerProtocol.shared.forget(m.address) }
        let app = AppMock()
        let g = app.device()
        let c = LibraryClient(address: m.address, fingerprint: m.fingerprint)
        let (v, _) = try await c.requestPairing(PairingRequest(deviceName: g.name, deviceKind: g.kind, platform: g.platform,
                                                                 capabilities: g.capabilities))
        #expect(ServerProtocol.shared.version(m.address) == (v1 ? .v1 : .v2))
        #expect(v.status == .waiting)
        #expect(m.pairingRequest?.capabilities == g.capabilities, "the body arrived complete through the translation")
        await #expect(throws: ControlError.self) { _ = try await c.confirmPairing(v.id, code: "000000") }
        let r = try await c.confirmPairing(v.id, code: MockLibrary.code)
        #expect(r.deviceId == MockLibrary.deviceID && r.token == MockLibrary.deviceToken)
        #expect(r.permissions.contains(.read))
        // After the probe every request used one prefix only
        let used = m.paths.filter { !$0.hasSuffix("/health") && !$0.hasSuffix("/gesundheit") }
        #expect(!used.isEmpty && used.allSatisfy { $0.hasPrefix(v1 ? "/api/v1/" : "/api/v2/") }, "\(used)")
    }

    @Test("Server path: capabilities, state, commands and events", arguments: [false, true])
    func commands(v1: Bool) async throws {
        let m = try MockLibrary()
        m.v1Only = v1
        try await m.start()
        let app = AppMock()
        _ = try await app.connectServer(address: m.address, fingerprint: m.fingerprint)
        _ = try await app.pairServer(code: MockLibrary.code)
        let k = catalog(forValue: app)
        let method = DevicePath(app: app) { k }
        method.minimumInterval = .milliseconds(300)
        method.tick = .milliseconds(50)
        method.waitTimes = [0, 1]
        defer { m.stop(); method.stop(); ServerProtocol.shared.forget(m.address) }
        method.start(DevicePath.Account(address: m.address, fingerprint: m.fingerprint, token: MockLibrary.deviceToken,
                                        deviceID: MockLibrary.deviceID))
        #expect(await waitFor { method.status == .connected && m.connected }, "\(method.status) \(method.lastError ?? "-")")
        #expect(m.capabilities == app.device().capabilities)
        #expect(await waitFor { !m.states.isEmpty })
        #expect(m.states.first?.status == .empty)
        let remote = RemoteController(server: m)
        #expect(await remote.sendMessage(["title_id": "tit-0001", "audio_language": "en", "position": 600], path: "playback") == 202)
        #expect(await waitFor { app.address == "title:tit-0001" })
        #expect(app.position == 600)
        #expect(await waitFor { m.states.last?.status == .playing })
        #expect(await remote.sendMessage(["command": "pause"]) == 202)
        #expect(await waitFor { m.states.last?.status == .paused })
        #expect(method.lastError == nil, "\(method.lastError ?? "")")
    }
}
