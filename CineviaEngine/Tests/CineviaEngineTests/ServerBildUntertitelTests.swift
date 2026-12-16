import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import CineviaEngine

/// Attrappe des Servers fuer `format=bilder`: Zeitplan als JSON und PNG je Nummer, zaehlt Anfragen und wie viele
/// gleichzeitig laufen. `verzoegerung` haelt jede Bildanfrage auf, `kaputt` antwortet fuer diese Nummern mit 404.
actor BildAttrappe {
    let zeitplan: Data
    var anfragen: [String] = []
    var gleichzeitig = 0
    var hoechstens = 0
    let verzoegerung: Duration
    let kaputt: Set<Int>
    let zeitplanKaputt: Bool
    /// So oft antwortet der Zeitplan mit 503 untertitel_wird_gelesen (Server liest das Abbild noch), dann normal
    var wirdGelesen = 0

    static let wurzel = URL(string: "https://server.test:8443/api/v1/dateien/dat-7/untertitel/3?format=bilder")!

    init(eintraege: [(Double, Double, Bool)], verzoegerung: Duration = .milliseconds(30), kaputt: Set<Int> = [],
         zeitplanKaputt: Bool = false, wirdGelesen: Int = 0) {
        self.wirdGelesen = wirdGelesen
        var liste: [[String: Any]] = []
        for (i, e) in eintraege.enumerated() {
            var d: [String: Any] = ["nummer": i, "start": e.0, "ende": e.1, "bild": "/api/v1/dateien/dat-7/untertitel/3/bilder/\(i)",
                                    "x": 100 + i, "y": 400, "breite": 40, "hoehe": 10]
            if e.2 { d["erzwungen"] = true }
            liste.append(d)
        }
        zeitplan = try! JSONSerialization.data(withJSONObject: ["spur": 3, "aufloesung": ["breite": 720, "hoehe": 576], "eintraege": liste])
        self.verzoegerung = verzoegerung
        self.kaputt = kaputt
        self.zeitplanKaputt = zeitplanKaputt
    }

    func holen(_ url: URL) async throws -> Data {
        anfragen.append(url.path + (url.query.map { "?" + $0 } ?? ""))
        if url.path.hasSuffix("/untertitel/3") {
            if zeitplanKaputt { throw URLError(.badServerResponse, userInfo: ["status": 406]) }
            if wirdGelesen > 0 {
                wirdGelesen -= 1
                throw ServerUntertitelWirdGelesen(prozent: 40 + wirdGelesen, vor: 0, wiederholenNach: 0.05)
            }
            return zeitplan
        }
        gleichzeitig += 1
        hoechstens = max(hoechstens, gleichzeitig)
        try? await Task.sleep(for: verzoegerung)
        gleichzeitig -= 1
        let n = Int(url.lastPathComponent) ?? -1
        if kaputt.contains(n) { throw URLError(.badServerResponse, userInfo: ["status": 404]) }
        return Self.png(breite: 40, hoehe: 10)
    }

    var bildAnfragen: [String] { anfragen.filter { $0.contains("/bilder/") } }

    nonisolated var holer: ServerBildSpur.Holer { { url in try await self.holen(url) } }

    static func png(breite: Int, hoehe: Int) -> Data {
        let ctx = CGContext(data: nil, width: breite, height: hoehe, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 2, y: 2, width: breite - 4, height: hoehe - 4))
        let d = NSMutableData()
        let ziel = CGImageDestinationCreateWithData(d, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(ziel, ctx.makeImage()!, nil)
        CGImageDestinationFinalize(ziel)
        return d as Data
    }
}

@Suite("Bilduntertitel vom Server")
struct ServerBildUntertitelTests {
    /// 40 Eintraege zu je 1 s, Luecke von 0,2 s dazwischen; Nummer 5 erzwungen
    static func plan() -> [(Double, Double, Bool)] {
        var r: [(Double, Double, Bool)] = []
        for i in 0..<40 {
            let start = Double(i) * 1.2
            r.append((start, start + 1, i == 5))
        }
        return r
    }

    func warte(_ bedingung: () async -> Bool) async {
        for _ in 0..<200 where !(await bedingung()) { try? await Task.sleep(for: .milliseconds(10)) }
    }

    @Test func zeitplanLesen() throws {
        let json = #"{"spur":5,"aufloesung":{"breite":720,"hoehe":576},"eintraege":[{"nummer":0,"start":62.48,"ende":65.2,"bild":"/api/v1/dateien/dat-0042/untertitel/5/bilder/0","x":188,"y":478,"breite":344,"hoehe":62},{"nummer":2,"start":66.04,"ende":68.36,"bild":"/api/v1/dateien/dat-0042/untertitel/5/bilder/2","x":152,"y":446,"breite":416,"hoehe":94,"erzwungen":true}]}"#
        let p = try JSONDecoder().decode(ServerBildZeitplan.self, from: Data(json.utf8))
        #expect(p.aufloesung == .init(breite: 720, hoehe: 576))
        #expect(p.eintraege.map(\.nummer) == [0, 2])
        #expect(p.eintraege[1].erzwungen == true && p.eintraege[0].erzwungen == nil)
        #expect(ServerBildSpur.index(p.eintraege, at: 63, nurErzwungen: false) == 0)
        #expect(ServerBildSpur.index(p.eintraege, at: 65.5, nurErzwungen: false) == nil)   // Luecke
        #expect(ServerBildSpur.index(p.eintraege, at: 63, nurErzwungen: true) == nil)
        #expect(ServerBildSpur.index(p.eintraege, at: 67, nurErzwungen: true) == 1)
        #expect(ServerBildSpur.index(p.eintraege, at: 10, nurErzwungen: false) == nil)
    }

    @Test func bildErstNachDemLaden() async throws {
        let a = BildAttrappe(eintraege: Self.plan())
        let s = ServerBildSpur(zeitplan: BildAttrappe.wurzel, holen: a.holer)
        #expect(s.bild(at: 0.5) == nil)
        s.starten()
        await warte { s.zeitplan != nil }
        #expect(s.statistik.zeitplan == "bereit" && s.statistik.eintraege == 40 && s.statistik.erzwungene == 1)
        #expect(s.bild(at: 0.5) == nil)          // noch nicht geladen
        s.vorladen(ab: 0.5)
        await warte { s.bild(at: 0.5) != nil }
        let b = try #require(s.bild(at: 0.5))
        #expect(b.frame == CGRect(x: 100, y: 400, width: 40, height: 10))
        #expect(b.canvas == CGSize(width: 720, height: 576))
        #expect(b.image.width == 40 && b.image.height == 10)
        #expect(b.time == Nanoseconds.from(seconds: 0))
        #expect(s.bild(at: 1.1) == nil)          // Luecke zwischen zwei Eintraegen
        // Bildpfade relativ zur Serverwurzel aufgeloest, Token-Weg wie beim Zeitplan
        let pfade = await a.anfragen
        #expect(pfade.first == "/api/v1/dateien/dat-7/untertitel/3?format=bilder")
        #expect(pfade.contains("/api/v1/dateien/dat-7/untertitel/3/bilder/0"))
    }

    @Test func hoechstensZweiImFlugUndBegrenzterSpeicher() async throws {
        let a = BildAttrappe(eintraege: Self.plan(), verzoegerung: .milliseconds(40))
        let s = ServerBildSpur(zeitplan: BildAttrappe.wurzel, holen: a.holer)
        s.starten()
        await warte { s.zeitplan != nil }
        // Wiedergabe in 0,1-s-Schritten ueber 40 Eintraege (48 s), wie der Takt der Engine (schneller)
        var t = 0.0
        var verpasst: Set<Int> = []
        while t < 47 {
            s.vorladen(ab: t)
            if let i = ServerBildSpur.index(s.zeitplan!.eintraege, at: t, nurErzwungen: false), s.bild(at: t) == nil { verpasst.insert(i) }
            #expect(s.statistik.imFlug <= ServerBildSpur.gleichzeitig)
            #expect(s.statistik.zwischenspeicher <= ServerBildSpur.grenze)
            try await Task.sleep(for: .milliseconds(12))
            t += 0.1
        }
        #expect(await a.hoechstens <= 2)
        #expect(s.statistik.hoechstensImFlug <= 2)
        // jedes Bild genau einmal geholt, keins doppelt
        let bilder = await a.bildAnfragen
        #expect(Set(bilder).count == bilder.count)
        #expect(bilder.count >= 38)
        // nur das erste Bild kommt spaet (es wird erst mit der Zeit gefragt), danach ist das Vorladen voraus
        #expect(verpasst.subtracting([0]).isEmpty, "verpasst \(verpasst.sorted())")
    }

    @Test func nurErzwungeneUndVorlaufGrenze() async throws {
        let a = BildAttrappe(eintraege: Self.plan())
        let s = ServerBildSpur(zeitplan: BildAttrappe.wurzel, holen: a.holer)
        s.starten()
        await warte { s.zeitplan != nil }
        s.vorladen(ab: 0, nurErzwungen: true)
        await warte { s.statistik.bilderGeladen == 1 && s.statistik.imFlug == 0 }
        // nur Nummer 5 ist erzwungen: genau dieses Bild geholt
        #expect(await a.bildAnfragen == ["/api/v1/dateien/dat-7/untertitel/3/bilder/5"])
        #expect(s.bild(at: 6.5, nurErzwungen: true) != nil)
        #expect(s.bild(at: 0.5, nurErzwungen: true) == nil)
        // ohne Einschraenkung holt ein Aufruf hoechstens zwei, nach dem Laden bis zum Vorlauf von vier
        s.vorladen(ab: 20)
        #expect(s.statistik.imFlug == 2)
        await warte { s.statistik.imFlug == 0 }
        s.vorladen(ab: 20)
        await warte { s.statistik.imFlug == 0 }
        s.vorladen(ab: 20)
        #expect(s.statistik.imFlug == 0)
        #expect(await a.bildAnfragen.count == 1 + ServerBildSpur.vorlauf)
    }

    @Test func fehlerHoechstensZweimal() async throws {
        let a = BildAttrappe(eintraege: Self.plan(), verzoegerung: .milliseconds(1), kaputt: [0])
        let s = ServerBildSpur(zeitplan: BildAttrappe.wurzel, holen: a.holer)
        s.starten()
        await warte { s.zeitplan != nil }
        for _ in 0..<6 {
            s.vorladen(ab: 0.2)
            await warte { s.statistik.imFlug == 0 }
        }
        let null = await a.bildAnfragen.filter { $0.hasSuffix("/bilder/0") }
        #expect(null.count == 2)
        #expect(s.statistik.fehler == 2)
        #expect(s.bild(at: 0.2) == nil)

        let b = BildAttrappe(eintraege: Self.plan(), zeitplanKaputt: true)
        let k = ServerBildSpur(zeitplan: BildAttrappe.wurzel, holen: b.holer)
        k.starten()
        await warte { k.statistik.zeitplan != "laedt" }
        #expect(k.statistik.zeitplan == "fehler: HTTP 406")
        k.vorladen(ab: 0)
        #expect(await b.bildAnfragen.isEmpty)
    }

    @Test("Engine: Spur aufnehmen, waehlen, Bild zur Zeit der Wiedergabe", .enabled(if: Testdaten.vorhanden))
    @MainActor
    func engineZeigtServerBild() async throws {
        var sekunden: [(Double, Double, Bool)] = []
        for i in 0..<60 { sekunden.append((Double(i), Double(i) + 0.9, false)) }
        let a = BildAttrappe(eintraege: sekunden, verzoegerung: .milliseconds(5))
        let e = PlaybackEngine()
        e.open(url: Testdaten.url("h264_aac.mkv"))
        for _ in 0..<200 where e.state != .paused && e.state != .ready { try await Task.sleep(for: .milliseconds(20)) }
        let vorher = e.tracks.count
        let n = e.addServerSubtitles([.init(spur: 3, format: "vobsub", language: "ger", zeitplan: BildAttrappe.wurzel)], fetch: a.holer)
        #expect(n == [PlaybackEngine.serverSubtitleBase + 3])
        #expect(e.tracks.count == vorher + 1)
        let t = try #require(e.tracks.last)
        #expect(t.isServerImages && t.isPlayable && t.kind == "subtitle" && t.codec == "VobSub" && t.detail.hasPrefix("Bild"))
        // Ohne Wahl wird nichts geladen (Pi-schonend)
        try await Task.sleep(for: .milliseconds(100))
        #expect(await a.anfragen.isEmpty)
        e.selectSubtitleTrack(n[0])
        e.seek(to: 2.3)
        for _ in 0..<200 where e.isSeeking { try await Task.sleep(for: .milliseconds(20)) }
        e.play()
        for _ in 0..<150 where e.subtitleImage == nil { try await Task.sleep(for: .milliseconds(20)) }
        let b = try #require(e.subtitleImage)
        // Zeitbasis der Engine: das Bild gehoert zur laufenden Sekunde
        #expect(abs(b.time.seconds - e.currentTime.rounded(.down)) <= 1)
        #expect(b.canvas == CGSize(width: 720, height: 576))
        let d = await e.diagnostics()
        #expect(d.subtitleSource == "Server-Bilder")
        #expect(d.serverSubtitles?.zeitplan == "bereit")
        #expect((d.serverSubtitles?.hoechstensImFlug ?? 9) <= 2)
        // Versatz: +1 s zeigt das Bild der Sekunde davor
        // Unter Last (nachweis4-engine-3, Last 56) lag das Bild neben `soll`: `currentTime` folgt dem periodischen Tick und
        // hinkt dem Takt nach, und `pause()` setzt die Rate erst auf der Takt-Queue. Die Engine waehlt das Bild nach dem Takt
        // (`taktZeit()`), also hier warten, bis der Takt steht, und `soll` aus dem Takt rechnen
        e.pause()
        var jetzt = await e.diagnostics().time
        for _ in 0..<100 {
            try await Task.sleep(for: .milliseconds(30))
            let t = await e.diagnostics().time
            if t == jetzt { break }
            jetzt = t
        }
        e.setSubtitleOffset(1)
        let soll = (jetzt - 1).rounded(.down)
        for _ in 0..<100 where e.subtitleImage.map({ abs($0.time.seconds - soll) >= 0.01 }) ?? false {
            try await Task.sleep(for: .milliseconds(20))
        }
        if let b2 = e.subtitleImage { #expect(abs(b2.time.seconds - soll) < 0.01) }
        // Aus: kein Bild mehr
        e.selectSubtitleTrack(nil)
        #expect(e.subtitleImage == nil)
        e.close()
    }

    @Test("Engine: unspielbare eigene Spur wird durch die Server-Spur ersetzt")
    @MainActor
    func ersetzen() async throws {
        let e = PlaybackEngine()
        // ohne geoeffnete Datei: keine eigene Spur 3, also neue Nummer
        let n = e.addServerSubtitles([.init(spur: 3, format: "pgs", language: "eng", zeitplan: BildAttrappe.wurzel, replaces: 3)],
                                     fetch: BildAttrappe(eintraege: []).holer)
        #expect(n == [PlaybackEngine.serverSubtitleBase + 3])
        #expect(e.tracks.first?.detail == "Bild (PGS, Server)")
    }

    /// 503 untertitel_wird_gelesen (Server 0.3.0 liest Bildspuren aus Abbildern beim ersten Mal): die Spur wartet mit
    /// Fortschritt, fragt nach Retry-After wieder und ist danach bereit; abgewaehlt fragt sie nicht weiter.
    @Test func wirdGelesenWartetUndFragtWieder() async throws {
        let a = BildAttrappe(eintraege: [(1, 2, false)], wirdGelesen: 2)
        let spur = ServerBildSpur(zeitplan: BildAttrappe.wurzel, holen: a.holer)
        spur.starten()
        try await Task.sleep(for: .milliseconds(20))
        let w = spur.statistik
        #expect(w.zeitplan.hasPrefix("wird gelesen"), "\(w.zeitplan)")
        #expect(spur.wirdGelesen != nil)
        spur.starten()   // zweiter Aufruf waehrend des Wartens: keine zweite Schleife
        for _ in 0..<100 where spur.zeitplan == nil { try await Task.sleep(for: .milliseconds(10)) }
        let s = spur.statistik
        #expect(s.zeitplan == "bereit")
        #expect(s.wirdGelesenAnfragen == 2)
        #expect(s.wirdGelesenProzent == nil)
        #expect(await a.anfragen.filter { $0.hasSuffix("format=bilder") }.count == 3)
        // Abgewaehlt: keine weiteren Anfragen
        let b = BildAttrappe(eintraege: [(1, 2, false)], wirdGelesen: 1000)
        let zweite = ServerBildSpur(zeitplan: BildAttrappe.wurzel, holen: b.holer)
        zweite.starten()
        try await Task.sleep(for: .milliseconds(120))
        zweite.beenden()
        let n = await b.anfragen.count
        try await Task.sleep(for: .milliseconds(200))
        #expect(await b.anfragen.count <= n + 1)
    }

    @Test func wirdGelesenAusAntwort() {
        let daten = try! JSONSerialization.data(withJSONObject: [
            "type": "about:blank", "status": 503, "code": "untertitel_wird_gelesen", "detail_code": "untertitel_wird_gelesen",
            "detail_werte": ["datei_id": "dat-215", "prozent": 42, "vor": 1]])
        let w = ServerUntertitelWirdGelesen.aus(status: 503, kopf: ["Retry-After": "30"], daten: daten)
        #expect(w == ServerUntertitelWirdGelesen(prozent: 42, vor: 1, wiederholenNach: 30))
        #expect(ServerUntertitelWirdGelesen.aus(status: 503, kopf: [:], daten: daten)?.wiederholenNach == 5)
        #expect(ServerUntertitelWirdGelesen.aus(status: 500, kopf: [:], daten: daten) == nil)
        let anders = try! JSONSerialization.data(withJSONObject: ["code": "zu_viele_anfragen"])
        #expect(ServerUntertitelWirdGelesen.aus(status: 503, kopf: [:], daten: anders) == nil)
    }

}
