import FilmhortProtokoll
import Foundation
import Testing
@testable import FilmhortSteuerung

/// 429 mit Retry-After (Anfragegrenze des Servers ab Sitzung 17): abwarten, hoechstens zweimal wiederholen, nie Schleife.
@Suite("Anfragegrenze", .serialized)
struct AnfragegrenzeTests {
    @Test func retryAfterLesen() {
        #expect(Anfragegrenze.warteSekunden("2") == 2)
        #expect(Anfragegrenze.warteSekunden("0.5") == 0.5)
        #expect(Anfragegrenze.warteSekunden(nil) == 1)
        #expect(Anfragegrenze.warteSekunden("quatsch") == 1)
        #expect(Anfragegrenze.warteSekunden("-3") == 0)
        let jetzt = Date(timeIntervalSince1970: 1_800_000_000)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        #expect(abs(Anfragegrenze.warteSekunden(f.string(from: jetzt.addingTimeInterval(7)), jetzt: jetzt) - 7) < 1)
    }

    @Test func wartetUndWiederholt() async throws {
        await Anfragegrenze.geteilt.zuruecksetzen()
        let m = try MockMediathek()
        try await m.starte()
        defer { m.stoppe() }
        m.grenze(2, retryAfter: "1")
        let c = MediathekClient(adresse: m.adresse, fingerabdruck: m.fingerabdruck)
        let t0 = Date()
        let a = try await c.json(ServerAuskunft.self, "GET", "/server")
        #expect(a.last?.iowaitProzent == 95)
        let z = m.anfragen
        #expect(z.count == 3)                                    // zwei Abweisungen, dann durch
        #expect(Date().timeIntervalSince(t0) >= 1.9)             // je 1 s gewartet
        if z.count == 3 { #expect(z[1].timeIntervalSince(z[0]) >= 0.9 && z[2].timeIntervalSince(z[1]) >= 0.9) }
        let s = await Anfragegrenze.geteilt.stand()
        #expect(s.abweisungen == 2 && s.aufgegeben == 0)
    }

    /// Nach einem 429 gehen die naechsten Anfragen an diesen Server im Takt (0,4 s Abstand) statt im Buendel
    @Test func taktNachAbweisung() async throws {
        await Anfragegrenze.geteilt.zuruecksetzen()
        let m = try MockMediathek()
        try await m.starte()
        defer { m.stoppe() }
        m.grenze(1, retryAfter: "0.3")
        let c = MediathekClient(adresse: m.adresse, fingerabdruck: m.fingerabdruck)
        _ = try await c.sende("GET", "/server")                  // ein 429, dann durch
        let start = Date()
        async let a = c.sende("GET", "/server")
        async let b = c.sende("GET", "/server")
        async let d = c.sende("GET", "/server")
        _ = try await (a, b, d)
        let z = m.anfragen.suffix(3).sorted()
        #expect(z.count == 3)
        // Gegen den Start gemessen, nicht untereinander: der Mock stempelt beim Empfang, und eine unter Last verzoegerte
        // erste Anfrage rueckte an die zweite heran (GitHub-Runner: Abstand unter 0,35 s, obwohl im Takt gesendet).
        // Verzoegerung schiebt nur nach hinten; im Buendel kaemen alle drei gleich nach dem Start
        if z.count == 3 {
            #expect(z[1].timeIntervalSince(start) >= 0.35 && z[2].timeIntervalSince(start) >= 0.75,
                    "Empfang nach \(z.map { ($0.timeIntervalSince(start) * 1000).rounded() }) ms")
        }
        await Anfragegrenze.geteilt.zuruecksetzen()
        // ohne 429 kein Takt
        let t0 = Date()
        async let e = c.sende("GET", "/server")
        async let f = c.sende("GET", "/server")
        _ = try await (e, f)
        #expect(Date().timeIntervalSince(t0) < 0.35)
    }

    @Test func hoechstensDreiVersuche() async throws {
        await Anfragegrenze.geteilt.zuruecksetzen()
        let m = try MockMediathek()
        try await m.starte()
        defer { m.stoppe() }
        m.grenze(100, retryAfter: "0.3")
        let c = MediathekClient(adresse: m.adresse, fingerabdruck: m.fingerabdruck)
        await #expect(throws: SteuerFehler.self) { _ = try await c.sende("GET", "/server") }
        do { _ = try await c.sende("GET", "/server") } catch let f as SteuerFehler {
            #expect(f.status == 429 && f.code == "zu_viele_anfragen")
        }
        #expect(m.anfragen.count == 6)                           // zwei Aufrufe zu je drei Versuchen, keine Schleife
        #expect(await Anfragegrenze.geteilt.stand().aufgegeben == 2)
    }

    @Test func langeSperreNichtAbwarten() async throws {
        await Anfragegrenze.geteilt.zuruecksetzen()
        let m = try MockMediathek()
        try await m.starte()
        defer { m.stoppe() }
        m.grenze(1, retryAfter: "900")                           // wie die PIN-Sperre: 15 Minuten
        let c = MediathekClient(adresse: m.adresse, fingerabdruck: m.fingerabdruck)
        let t0 = Date()
        await #expect(throws: SteuerFehler.self) { _ = try await c.sende("GET", "/server") }
        #expect(Date().timeIntervalSince(t0) < 2)
        #expect(m.anfragen.count == 1)
    }

    @Test func andereAnfragenWartenMit() async throws {
        await Anfragegrenze.geteilt.zuruecksetzen()
        let m = try MockMediathek()
        try await m.starte()
        defer { m.stoppe() }
        m.grenze(1, retryAfter: "1")
        let c = MediathekClient(adresse: m.adresse, fingerabdruck: m.fingerabdruck)
        // fuenf gleichzeitig: eine trifft die Grenze, die anderen laufen vorher oder warten danach mit
        try await withThrowingTaskGroup(of: Void.self) { g in
            for _ in 0..<5 { g.addTask { _ = try await c.sende("GET", "/server") } }
            try await g.waitForAll()
        }
        #expect(m.anfragen.count == 6)
    }

    @Test func musterOhneKennungen() async {
        #expect(Anfragegrenze.muster("/titel/tit-30") == "/titel/{id}")
        #expect(Anfragegrenze.muster("/serien/ser-n-hafenamt-lindholm/folgen") == "/serien/{id}/folgen")
        #expect(Anfragegrenze.muster("/dateien/dat-29/kapitel") == "/dateien/{id}/kapitel")
        #expect(Anfragegrenze.muster("/listen/merkliste") == "/listen/merkliste")
        #expect(Anfragegrenze.muster("/auftraege/einreihen") == "/auftraege/einreihen")
        let g = Anfragegrenze()
        await g.zaehle("GET", "/titel/tit-1")
        await g.zaehle("GET", "/titel/tit-2")
        await g.zaehle("GET", "/listen/merkliste")
        let st = await g.stand()
        #expect(st.anfragen["GET /titel/{id}"] == 2)
        #expect(st.anfragenMinute["GET /listen/merkliste"] == 1)
        #expect(st.verlauf.count == 3)
    }
}
