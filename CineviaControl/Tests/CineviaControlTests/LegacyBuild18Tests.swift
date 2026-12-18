// Wire-compat for app build 18 and older (German names), remove after app build 18 is retired.
import Foundation
import Testing
@testable import CineviaControl

@Suite("Names of app build 18 stay readable")
struct LegacyBuild18Tests {
    @Test("Deep links with German hosts and query names lead to the same view")
    func oldDeepLinks() {
        #expect(ViewLink("example://titel/tit-7", schema: "example") == .title("tit-7"))
        #expect(ViewLink("example://serie/ser-1399", schema: "example") == .series("ser-1399"))
        #expect(ViewLink("example://mediathek?suche=a%20b", schema: "example") == .library(search: "a b"))
        #expect(ViewLink("example://abspielen/tit-7?datei=dat-3&position=600", schema: "example")
                == .play(title: "tit-7", file: "dat-3", position: 600))
        #expect(ViewLink("example://auswahl", schema: "example") == .selection)
        #expect(ViewLink("example://einstellungen", schema: "example") == .settings)
        #expect(ViewLink("example://wiedergabe", schema: "example") == .playback)
    }

    @Test("Keychain entries of build 18 are found under their old names")
    func oldKeychainNames() {
        #expect(LegacyBuild18.keychain(service: "x.y.control", account: "access_grants") ?? ("", "") == ("x.y.steuerung", "zugaenge"))
        #expect(LegacyBuild18.keychain(service: "x.y.control", account: "tls") ?? ("", "") == ("x.y.steuerung", "tls"))
        #expect(LegacyBuild18.keychain(service: "x.y.age_rating", account: "pin") ?? ("", "") == ("x.y.altersfreigabe", "pin"))
        #expect(LegacyBuild18.keychain(service: "x.y.server", account: "token") == nil)
        #expect(KeychainStore(service: "x.y.control", account: "tls").legacy?.service == "x.y.steuerung")
    }
}

@Suite("Stored JSON of app build 18")
struct LegacyJSONTests {
    struct Grant: Codable, Equatable {
        enum Role: String, Codable { case read, admin }
        var name: String
        var role: Role
        var created: Double
        var rights: [Role]
    }

    let legacy = LegacyJSON(keys: ["rolle": "role", "erstellt": "created", "rechte": "rights"],
                            values: ["role": ["lesen": "read", "verwalten": "admin"], "rights": ["lesen": "read", "verwalten": "admin"]])

    @Test func oldDocumentDecodes() throws {
        let old = Data(#"[{"name":"KI","rolle":"verwalten","erstellt":1766000000.25,"rechte":["lesen","verwalten"]}]"#.utf8)
        let g = try legacy.decode([Grant].self, from: old)
        #expect(g == [Grant(name: "KI", role: .admin, created: 1766000000.25, rights: [.read, .admin])])
    }

    @Test func currentDocumentStaysUnchanged() throws {
        let new = try JSONEncoder().encode([Grant(name: "lesen", role: .read, created: 1, rights: [.admin])])
        #expect(legacy.migrate(new) == new)
        #expect(try legacy.decode([Grant].self, from: new)[0].name == "lesen")
    }

    @Test func newKeyWinsOverOld() throws {
        let both = Data(#"{"name":"x","role":"read","rolle":"verwalten","created":2,"rights":[]}"#.utf8)
        #expect(try legacy.decode(Grant.self, from: both).role == .read)
    }

    @Test func valuesOnlyUnderTheirKey() throws {
        let old = Data(#"{"name":"lesen","rolle":"lesen","erstellt":0,"rechte":[]}"#.utf8)
        let g = try legacy.decode(Grant.self, from: old)
        #expect(g.name == "lesen" && g.role == .read)
    }
}

@Suite("Files of app build 18")
struct LegacyPathsTests {
    let paths = [("Katalog", "Catalog"), ("Catalog/zustand.json", "Catalog/state.json"), ("Catalog/antworten", "Catalog/responses")]

    func base() throws -> URL {
        let b = FileManager.default.temporaryDirectory.appending(path: "legacy-paths-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: b.appending(path: "Katalog/antworten/srv"), withIntermediateDirectories: true)
        try Data("{\"pfad\":[]}".utf8).write(to: b.appending(path: "Katalog/zustand.json"))
        try Data("1".utf8).write(to: b.appending(path: "Katalog/antworten/srv/titel.json"))
        try Data("2".utf8).write(to: b.appending(path: "Katalog/srv.json"))
        return b
    }

    @Test func oldCacheMovesCompletely() throws {
        let b = try base()
        defer { try? FileManager.default.removeItem(at: b) }
        #expect(LegacyPaths.move(in: b, paths) == ["Catalog", "Catalog/state.json", "Catalog/responses"])
        #expect(try Data(contentsOf: b.appending(path: "Catalog/state.json")) == Data("{\"pfad\":[]}".utf8))
        #expect(try Data(contentsOf: b.appending(path: "Catalog/responses/srv/titel.json")) == Data("1".utf8))
        #expect(try Data(contentsOf: b.appending(path: "Catalog/srv.json")) == Data("2".utf8))
        #expect(!FileManager.default.fileExists(atPath: b.appending(path: "Katalog").path))
        #expect(LegacyPaths.move(in: b, paths).isEmpty)
    }

    @Test func newNameWins() throws {
        let b = try base()
        defer { try? FileManager.default.removeItem(at: b) }
        try FileManager.default.createDirectory(at: b.appending(path: "Catalog"), withIntermediateDirectories: true)
        try Data("neu".utf8).write(to: b.appending(path: "Catalog/state.json"))
        LegacyPaths.move(in: b, paths)
        #expect(try Data(contentsOf: b.appending(path: "Catalog/state.json")) == Data("neu".utf8))
        #expect(FileManager.default.fileExists(atPath: b.appending(path: "Katalog/zustand.json").path))
    }
}

/// Documents as app build 18 wrote them (keychain, UserDefaults, restore file): after the migration they decode into
/// the current types, or equal the document the current app writes.
@Suite("Stored documents of app build 18 migrate losslessly")
struct LegacyDocumentTests {
    static func object(_ d: Data) throws -> NSDictionary { try #require(JSONSerialization.jsonObject(with: d) as? NSDictionary) }
    static func array(_ d: Data) throws -> NSArray { try #require(JSONSerialization.jsonObject(with: d) as? NSArray) }

    @Test("Access grants from the keychain: keys, roles, origin, salt and checksum")
    func accessGrants() throws {
        let old = Data(#"[{"id":"z1","name":"Claude","rolle":"verwalten","erstellt":787000000,"ablauf":788000000,"herkunft":"kopplung","salz":"AAEC","pruefsumme":"AwQF"},{"id":"z2","name":"TV","rolle":"lesen","erstellt":787000001,"herkunft":"app","salz":"","pruefsumme":""}]"#.utf8)
        let l = try JSONDecoder().decode([AccessGrant].self, from: LegacyBuild18.keychainContent(account: "access_grants", old))
        #expect(l.count == 2)
        #expect(l[0].role == .manage && l[0].origin == "pairing" && l[0].expiry == Date(timeIntervalSinceReferenceDate: 788000000))
        #expect(l[0].salt == Data([0, 1, 2]) && l[0].checksum == Data([3, 4, 5]))
        #expect(l[1].role == .read && l[1].expiry == nil && l[1].origin == "app")
        // Already current: unchanged
        let new = try JSONEncoder().encode(l)
        #expect(LegacyBuild18.keychainContent(account: "access_grants", new) == new)
    }

    @Test("TLS identity of the control service")
    func tlsMaterial() throws {
        let old = Data(#"{"privat":"AQI=","zertifikat":"AwQ=","gueltigBis":800000000,"dnsNamen":["tv.local"],"ipAdressen":["192.168.1.5"]}"#.utf8)
        let m = try JSONDecoder().decode(TLSIdentity.Material.self, from: LegacyBuild18.keychainContent(account: "tls", old))
        #expect(m.privateValue == Data([1, 2]) && m.certificate == Data([3, 4]))
        #expect(m.dnsNames == ["tv.local"] && m.ipAddresses == ["192.168.1.5"])
        #expect(m.validUntil == Date(timeIntervalSinceReferenceDate: 800000000))
    }

    @Test("Registered servers keep address, key, device and permissions")
    func registered() throws {
        let old = Data(#"{"adresse":"https://pi.local:8443","name":"Pi","fingerabdruck":"k1","geraetID":"dev-1","rechte":["lesen","abspielen","steuern","pflegen"],"tokenName":"TV","serverID":"srv-1"}"#.utf8)
        let n = try Self.object(LegacyBuild18.documents["server.registered"]!.migrate(old))
        #expect(n == ["address": "https://pi.local:8443", "name": "Pi", "fingerprint": "k1", "deviceID": "dev-1",
                      "permissions": ["read", "play", "control", "maintain"], "tokenName": "TV", "serverID": "srv-1"])
        let list = Data("[\(String(decoding: old, as: UTF8.self))]".utf8)
        #expect(try Self.array(LegacyBuild18.documents["server.more"]!.migrate(list)).count == 1)
    }

    @Test("Audio offset per variant: file prefix with server, URL variants unchanged")
    func offset() throws {
        let old = Data(#"[{"fassung":"datei:srv-1/dat-9","wert":{"tonMs":-40,"untertitelMs":120}},{"fassung":"url:https://x/a.mkv","wert":{"tonMs":10,"untertitelMs":0}}]"#.utf8)
        let n = try Self.array(LegacyBuild18.documents["app.offset"]!.migrate(old))
        #expect(n == [["variant": "file:srv-1/dat-9", "value": ["audioMs": -40, "subtitleMs": 120]],
                      ["variant": "url:https://x/a.mkv", "value": ["audioMs": 10, "subtitleMs": 0]]])
    }

    @Test("Unsent progress keeps position, duration, file and watched flag")
    func progress() throws {
        let old = Data(#"{"srv-1":{"tit-1":{"position":61.5,"dauer":5400,"datei_id":"dat-2","gesehen":false,"geaendert_am":"2026-12-20T10:00:00Z"}}}"#.utf8)
        let n = try Self.object(LegacyBuild18.documents["progress.pending"]!.migrate(old))
        #expect(n == ["srv-1": ["tit-1": ["position": 61.5, "duration": 5400, "file_id": "dat-2", "watched": false,
                                          "changed_at": "2026-12-20T10:00:00Z"]]])
    }

    @Test("Smoothing probe and consumption")
    func smoothing() throws {
        let probe = Data(#"{"geraet":"AppleTV14,1","system":"26.2","version":3,"datum":787000000,"dauerS":42,"vollstaendig":true,"eintraege":[{"modus":"niedrigeLatenz","klasse":"2160p@1080p","lauffaehig":true,"echtzeit24":true,"msMittel":8.5,"msMax":12,"aufrufe":40,"fehler":0,"zehnBit":true}]}"#.utf8)
        let p = try Self.object(LegacyBuild18.documents["app.smoothing.probe"]!.migrate(probe))
        #expect(p["device"] as? String == "AppleTV14,1" && p["complete"] as? Bool == true && p["durationS"] as? Int == 42)
        let e = try #require((p["items"] as? [NSDictionary])?.first)
        #expect(e == ["mode": "lowLatency", "resolutionClass": "2160p@1080p", "isRunnable": true, "realtime24": true,
                      "msMean": 8.5, "msMax": 12, "calls": 40, "failure": 0, "tenBit": true])
        let c = Data(#"{"mit":{"prozentJeMinute":0.4,"minuten":30,"vom":787000000},"ohne":null}"#.utf8)
        #expect(try Self.object(LegacyBuild18.documents["app.smoothing.consumption"]!.migrate(c))
                == ["with": ["percentPerMinute": 0.4, "minutes": 30, "asOf": 787000000], "without": NSNull()])
    }

    @Test("Restore file: path, library filter, section, sort and playback")
    func restoration() throws {
        let old = Data(#"{"pfad":["mediathek","serie:ser-1","titel:tit-7"],"gespeichert":787000000,"server":"srv-1","mediathek":{"suche":"","filter":"serien","jahrVon":1990,"sortierung":"-jahr","oben":"tit-7","bereich":"bibliothek"},"wiedergabe":{"titelID":"tit-7","dateiID":"dat-2","name":"Film","position":12.5,"dauer":5400}}"#.utf8)
        let n = try Self.object(LegacyBuild18.restoration.migrate(old))
        #expect(n == ["path": ["library", "series:ser-1", "title:tit-7"], "saved": 787000000, "server": "srv-1",
                      "library": ["search": "", "filter": "series", "yearFrom": 1990, "sort": "-year", "up": "tit-7",
                                  "range": "library"],
                      "playback": ["titleID": "tit-7", "fileID": "dat-2", "name": "Film", "position": 12.5, "duration": 5400]])
    }

    @Test("Lifecycle events")
    func lifecycle() throws {
        let old = Data(#"[{"zeit":787000000,"ereignis":"hintergrund","wiedergabe":"tit-7 12 s","schonerGesperrt":true,"fokusVorS":3,"speicherMB":210.5}]"#.utf8)
        #expect(try Self.array(LegacyBuild18.documents["app.lifecycle"]!.migrate(old))
                == [["time": 787000000, "event": "hintergrund", "playback": "tit-7 12 s", "screensaverBlocked": true,
                     "focusAgoS": 3, "memoryMB": 210.5]])
    }
}
