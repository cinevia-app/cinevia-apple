import Foundation
import Testing
@testable import CineviaEngine

/// Datei in Bewegung (Auftrag Engine 26, Punkt 2): `503 datei_in_bewegung` mit `Retry-After` wartet und liest denselben
/// Bereich erneut; ein `404` danach ist endgueltig; nach der Frist kommt der Fehler an.
@Suite("Datei in Bewegung", .serialized)
struct DateiBewegungTests {
    /// Antwortet der Reihe nach mit den Status aus `folge` (503 = datei_in_bewegung), danach mit 206
    final class Stummel: URLProtocol, @unchecked Sendable {
        nonisolated(unsafe) static var folge: [Int] = []
        nonisolated(unsafe) static var immer: Int?
        nonisolated(unsafe) static var retry = "1"
        nonisolated(unsafe) static var anfragen: [String] = []
        static let sperre = NSLock()
        static let inhalt = Data((0..<4096).map { UInt8($0 % 241) })

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        static func problem(_ status: Int) -> (Data, [String: String]) {
            if status == 503 {
                let j = #"{"type":"about:blank","title":"Service Unavailable","status":503,"code":"quelle_nicht_erreichbar","#
                    + #""detail":"Datei dat-1 liegt nicht mehr an ihrem Pfad","detail_code":"datei_in_bewegung","#
                    + #""detail_werte":{"datei_id":"dat-1","sekunden":62}}"#
                return (Data(j.utf8), ["Content-Type": "application/problem+json", "Retry-After": retry])
            }
            let j = #"{"type":"about:blank","title":"Not Found","status":404,"code":"nicht_gefunden","detail_code":"datei_fehlt"}"#
            return (Data(j.utf8), ["Content-Type": "application/problem+json"])
        }

        override func startLoading() {
            let st: Int? = Self.sperre.withLock {
                Self.anfragen.append(request.value(forHTTPHeaderField: "Range") ?? "-")
                if let i = Self.immer { return i }
                return Self.folge.isEmpty ? nil : Self.folge.removeFirst()
            }
            if let st {
                let (d, kopf) = Self.problem(st)
                let a = HTTPURLResponse(url: request.url!, statusCode: st, httpVersion: "HTTP/1.1", headerFields: kopf)!
                client?.urlProtocol(self, didReceive: a, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: d)
                client?.urlProtocolDidFinishLoading(self)
                return
            }
            // ohne Range (Ordnerliste, kleine Datei, Untertitel): alles mit 200
            let r = request.value(forHTTPHeaderField: "Range") ?? ""
            let teile = r.dropFirst(6).split(separator: "-").compactMap { Int($0) }
            let von = teile.first ?? 0, bis = min(teile.count > 1 ? teile[1] : Self.inhalt.count - 1, Self.inhalt.count - 1)
            let kopf = r.isEmpty ? [:] : ["Content-Range": "bytes \(von)-\(bis)/\(Self.inhalt.count)"]
            let a = HTTPURLResponse(url: request.url!, statusCode: kopf.isEmpty ? 200 : 206, httpVersion: "HTTP/1.1", headerFields: kopf)!
            client?.urlProtocol(self, didReceive: a, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Self.inhalt.subdata(in: von..<(bis + 1)))
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}

        static func vorbereiten(_ f: [Int], immer i: Int? = nil, retry r: String = "1") {
            sperre.withLock { folge = f; immer = i; retry = r; anfragen = [] }
        }
    }

    static func sitzung() -> URLSession {
        let k = URLSessionConfiguration.ephemeral
        k.protocolClasses = [Stummel.self]
        return URLSession(configuration: k)
    }

    static func quelle() -> HTTPByteSource {
        HTTPByteSource(url: URL(string: "http://attrappe.invalid/api/v1/dateien/dat-1/stream")!, session: sitzung())
    }

    /// Wartezeiten des Servers (1 s) auf 50 ms verkuerzen
    static func bereit(frist: Double = 5) -> DateiBewegung {
        let b = DateiBewegung.geteilt
        b.zuruecksetzen()
        b.faktor = 0.05
        b.frist = frist
        return b
    }

    static func aufraeumen() {
        DateiBewegung.geteilt.faktor = 1
        DateiBewegung.geteilt.frist = 300
    }

    @Test("Antwort lesen: Retry-After vor detail_werte.sekunden, Grenzen, fremde 503 nicht")
    func lesen() {
        let (d, _) = Stummel.problem(503)
        #expect(DateiInBewegung.aus(status: 503, kopf: ["Retry-After": "7"], daten: d) == DateiInBewegung(wiederholenNach: 7, dateiID: "dat-1"))
        #expect(DateiInBewegung.aus(status: 503, kopf: ["retry-after": 30], daten: d)?.wiederholenNach == 30)
        // ohne Kopf: detail_werte.sekunden
        #expect(DateiInBewegung.aus(status: 503, kopf: [:], daten: d)?.wiederholenNach == 62)
        // Grenzen 1 … 120 s
        #expect(DateiInBewegung.aus(status: 503, kopf: ["Retry-After": "0"], daten: d)?.wiederholenNach == 1)
        #expect(DateiInBewegung.aus(status: 503, kopf: ["Retry-After": "900"], daten: d)?.wiederholenNach == 120)
        // weder Kopf noch Wert: 10 s
        let ohne = Data(#"{"status":503,"code":"datei_in_bewegung"}"#.utf8)
        #expect(DateiInBewegung.aus(status: 503, kopf: [:], daten: ohne) == DateiInBewegung(wiederholenNach: 10))
        // anderer Code, anderer Status, kein JSON
        #expect(DateiInBewegung.aus(status: 503, kopf: [:], daten: Data(#"{"code":"untertitel_wird_gelesen"}"#.utf8)) == nil)
        #expect(DateiInBewegung.aus(status: 404, kopf: [:], daten: d) == nil)
        #expect(DateiInBewegung.aus(status: 503, kopf: [:], daten: Data()) == nil)
    }

    @Test("Adresse: Datei und Weg")
    func adresse() {
        let u = URL(string: "https://pi:48443/api/v1/dateien/dat-9/inhalt/BDMV%2FSTREAM%2F00800.m2ts?zugang=x")!
        #expect(DateiBewegung.dateiID(u) == "dat-9")
        #expect(DateiBewegung.weg(u) == "inhalt")
        #expect(DateiBewegung.weg(URL(string: "https://pi/api/v1/dateien/dat-9/untertitel/10001?format=webvtt")!) == "untertitel")
        #expect(DateiBewegung.dateiID(URL(string: "http://x/film.mkv")!) == nil)
    }

    @Test("Zweimal 503, dann weiter: derselbe Bereich, Daten stimmen, Stand zaehlt")
    func weiter() async throws {
        let b = Self.bereit()
        defer { Self.aufraeumen() }
        Stummel.vorbereiten([503, 503])
        final class Gesehen: @unchecked Sendable { var wartet = 0; let sperre = NSLock() }
        let g = Gesehen()
        let id = b.beobachte { s in if s.wartet { g.sperre.withLock { g.wartet += 1 } } }
        defer { b.vergiss(id) }
        let beginn = Date()
        let d = try await Self.quelle().read(at: 1000, count: 100)
        #expect(d == Stummel.inhalt.subdata(in: 1000..<1100))
        let anfragen = Stummel.sperre.withLock { Stummel.anfragen }
        #expect(anfragen == ["bytes=1000-1099", "bytes=1000-1099", "bytes=1000-1099"])
        // zweimal 50 ms gewartet, keine Schleife
        #expect(Date().timeIntervalSince(beginn) >= 0.09)
        let s = b.aktuell
        #expect(!s.wartet)
        #expect(s.antworten == 2)
        #expect(s.weiter == 1 && s.weg == 0 && s.aufgegeben == 0)
        #expect(s.letzterAusgang == .weiter)
        #expect(s.datei == "dat-1")
        #expect(s.wege == ["stream": 2])
        #expect(s.naechsterVersuch == nil)
        #expect(g.sperre.withLock { g.wartet } == 2)
    }

    @Test("503, dann 404: endgueltig (weg), kein weiterer Versuch")
    func weg() async throws {
        let b = Self.bereit()
        defer { Self.aufraeumen() }
        Stummel.vorbereiten([503, 404])
        do {
            _ = try await Self.quelle().read(at: 0, count: 10)
            Issue.record("404 erwartet")
        } catch let ByteSourceError.http(status, _, code) {
            #expect(status == 404)
            #expect(code == "datei_fehlt")
        }
        #expect(Stummel.sperre.withLock { Stummel.anfragen.count } == 2)
        let s = b.aktuell
        #expect(s.weg == 1 && s.weiter == 0)
        #expect(s.letzterAusgang == .weg)
        #expect(!s.wartet)
    }

    @Test("404 ohne Bewegung zaehlt nicht als Bewegung")
    func ohneBewegung() async throws {
        let b = Self.bereit()
        defer { Self.aufraeumen() }
        Stummel.vorbereiten([404])
        await #expect(throws: ByteSourceError.self) { _ = try await Self.quelle().read(at: 0, count: 10) }
        #expect(b.aktuell == DateiBewegung.Stand())
    }

    @Test("Nach der Frist kommt 503 datei_in_bewegung an")
    func frist() async throws {
        Zeitmessung.beobachten()
        let b = Self.bereit(frist: 0.3)
        defer { Self.aufraeumen() }
        Stummel.vorbereiten([], immer: 503)
        let beginn = Date()
        do {
            _ = try await Self.quelle().read(at: 0, count: 10)
            Issue.record("503 erwartet")
        } catch let ByteSourceError.http(status, _, code) {
            #expect(status == 503)
            #expect(code == DateiInBewegung.code)
        }
        let dauer = Date().timeIntervalSince(beginn)
        #expect(dauer >= 0.25 && dauer < 3)
        let n = Stummel.sperre.withLock { Stummel.anfragen.count }
        // 50 ms Abstand bei 0,3 s Frist: etwa 7 Anfragen, keine Schleife; ausgelastet mindestens 2 (wie Wiederverbindung)
        #expect(n >= Int(Zeitmessung.grenze(4, unterLast: 2)) && n <= 9, "\(n) Anfragen, \(Zeitmessung.lastText)")
        #expect(b.aktuell.aufgegeben == 1)
        #expect(b.aktuell.letzterAusgang == .aufgegeben)
    }

    @Test("Abbruch waehrend des Wartens zaehlt nicht und gibt den Stand frei")
    func abbruch() async throws {
        let b = Self.bereit(frist: 300)
        defer { Self.aufraeumen() }
        b.faktor = 1
        Stummel.vorbereiten([], immer: 503, retry: "30")
        let q = Self.quelle()
        let t = Task { try await q.read(at: 0, count: 10) }
        for _ in 0..<100 where !b.aktuell.wartet { try await Task.sleep(for: .milliseconds(20)) }
        #expect(b.aktuell.wartet)
        // Der Server nannte 30 s: naechster Versuch entsprechend weit weg
        #expect((b.aktuell.naechsterVersuch?.timeIntervalSinceNow ?? 0) > 20)
        t.cancel()
        _ = await t.result
        let s = b.aktuell
        #expect(!s.wartet)
        #expect(s.weiter == 0 && s.weg == 0 && s.aufgegeben == 0)
        #expect(s.letzterAusgang == nil)
    }

    @Test("Disc-Inhalt: Ordnerliste und kleine Datei warten ebenso; 404 danach heisst nicht da")
    func inhalt() async throws {
        let b = Self.bereit()
        defer { Self.aufraeumen() }
        let p = InhaltFileProvider(root: URL(string: "http://attrappe.invalid/api/v1/dateien/dat-1/inhalt/")!, session: Self.sitzung())
        Stummel.vorbereiten([503])
        let d = try await p.contents(of: "BDMV/index.bdmv")
        #expect(d == Stummel.inhalt)
        #expect(b.aktuell.wege == ["inhalt": 1])
        #expect(b.aktuell.weiter == 1)
        Stummel.vorbereiten([503, 404])
        #expect(try await p.contents(of: "BDMV/index.bdmv") == nil)
        #expect(b.aktuell.weg == 1)
    }

    @Test("Untertitel-Holer wartet; 404 danach ist endgueltig")
    func untertitel() async throws {
        let b = Self.bereit()
        defer { Self.aufraeumen() }
        let u = URL(string: "http://attrappe.invalid/api/v1/dateien/dat-1/untertitel/10001?format=webvtt")!
        Stummel.vorbereiten([503, 503])
        let d = try await ServerBildSpur.hole(u, kopf: [:], sitzung: Self.sitzung())
        #expect(d == Stummel.inhalt)
        #expect(b.aktuell.wege == ["untertitel": 2])
        Stummel.vorbereiten([503, 404])
        await #expect(throws: URLError.self) { _ = try await ServerBildSpur.hole(u, kopf: [:], sitzung: Self.sitzung()) }
        #expect(b.aktuell.letzterAusgang == .weg)
    }
}
