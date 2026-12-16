import Foundation
import Testing
@testable import CineviaEngine

/// Server weg und wieder da (Auftrag Engine 12, Punkt 1): `HTTPByteSource` verbindet mit Backoff neu und liest denselben
/// Bereich; nach der Frist kommt der Fehler an; 404 wird nicht wiederholt.
@Suite("Wiederverbindung", .serialized)
struct WiederverbindungTests {
    /// Antwortet auf die ersten `fehlschlaege` Anfragen mit einem Verbindungsfehler bzw. `status`, danach mit 206
    final class Stummel: URLProtocol, @unchecked Sendable {
        nonisolated(unsafe) static var fehlschlaege = 0
        nonisolated(unsafe) static var status = 0
        nonisolated(unsafe) static var anfragen: [String] = []
        static let sperre = NSLock()
        static let inhalt = Data((0..<4096).map { UInt8($0 % 251) })

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            let (n, st) = Self.sperre.withLock { () -> (Int, Int) in
                Self.anfragen.append(request.value(forHTTPHeaderField: "Range") ?? "-")
                return (Self.anfragen.count, Self.status)
            }
            if n <= Self.sperre.withLock({ Self.fehlschlaege }) {
                if st > 0 {
                    let a = HTTPURLResponse(url: request.url!, statusCode: st, httpVersion: "HTTP/1.1", headerFields: [:])!
                    client?.urlProtocol(self, didReceive: a, cacheStoragePolicy: .notAllowed)
                    client?.urlProtocolDidFinishLoading(self)
                } else {
                    client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
                }
                return
            }
            let r = request.value(forHTTPHeaderField: "Range") ?? "bytes=0-0"
            let teile = r.dropFirst(6).split(separator: "-").compactMap { Int($0) }
            let von = teile[0], bis = min(teile[1], Self.inhalt.count - 1)
            let a = HTTPURLResponse(url: request.url!, statusCode: 206, httpVersion: "HTTP/1.1",
                                    headerFields: ["Content-Range": "bytes \(von)-\(bis)/\(Self.inhalt.count)"])!
            client?.urlProtocol(self, didReceive: a, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Self.inhalt.subdata(in: von..<(bis + 1)))
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}

        static func vorbereiten(fehlschlaege f: Int, status s: Int = 0) {
            sperre.withLock { fehlschlaege = f; status = s; anfragen = [] }
        }
    }

    static func quelle() -> HTTPByteSource {
        let k = URLSessionConfiguration.ephemeral
        k.protocolClasses = [Stummel.self]
        return HTTPByteSource(url: URL(string: "http://attrappe.invalid/api/v1/dateien/dat-1/stream")!, session: URLSession(configuration: k))
    }

    @Test("Verbindung abgelehnt, dann wieder da: derselbe Bereich, Daten stimmen")
    func wiederDa() async throws {
        let netz = NetzWiederverbindung.geteilt
        netz.zuruecksetzen()
        netz.abstaende = [0.05, 0.1]
        // Geprueft werden Daten und Anfragen, nicht die Frist: unter der parallelen Suite kam der zweite Versuch (0,05 s)
        // erst nach ueber 5 s Wanduhr dran, und der Test gab auf (26.11.2026, build/pruefung-53/engine-1/-2.log)
        netz.frist = 30
        defer { netz.abstaende = [1, 2, 4, 8, 16]; netz.frist = 60 }
        Stummel.vorbereiten(fehlschlaege: 3)
        let d = try await Self.quelle().read(at: 1000, count: 100)
        #expect(d == Stummel.inhalt.subdata(in: 1000..<1100))
        let anfragen = Stummel.sperre.withLock { Stummel.anfragen }
        #expect(anfragen.count == 4)
        #expect(Set(anfragen) == ["bytes=1000-1099"])
        let s = netz.aktuell
        #expect(!s.verbindet)
        #expect(s.versuche == 3)
        #expect(s.wiederverbunden == 1)
    }

    @Test("503 gilt als voruebergehend, 404 nicht")
    func status() async throws {
        let netz = NetzWiederverbindung.geteilt
        netz.zuruecksetzen()
        netz.abstaende = [0.05]
        netz.frist = 5
        defer { netz.abstaende = [1, 2, 4, 8, 16]; netz.frist = 60 }
        Stummel.vorbereiten(fehlschlaege: 2, status: 503)
        _ = try await Self.quelle().read(at: 0, count: 10)
        #expect(Stummel.sperre.withLock { Stummel.anfragen.count } == 3)

        Stummel.vorbereiten(fehlschlaege: 2, status: 404)
        await #expect(throws: ByteSourceError.self) { _ = try await Self.quelle().read(at: 0, count: 10) }
        #expect(Stummel.sperre.withLock { Stummel.anfragen.count } == 1)
    }

    @Test("Nach der Frist kommt der Fehler an")
    func aufgegeben() async throws {
        Zeitmessung.beobachten()
        let netz = NetzWiederverbindung.geteilt
        netz.zuruecksetzen()
        netz.abstaende = [0.1]
        netz.frist = 0.5
        defer { netz.abstaende = [1, 2, 4, 8, 16]; netz.frist = 60 }
        Stummel.vorbereiten(fehlschlaege: 1000)
        let beginn = Date()
        await #expect(throws: URLError.self) { _ = try await Self.quelle().read(at: 0, count: 10) }
        let dauer = Date().timeIntervalSince(beginn)
        #expect(dauer >= 0.45 && dauer < 3)
        let n = Stummel.sperre.withLock { Stummel.anfragen.count }
        // Abstand 0,1 s bei 0,5 s Frist: etwa 6 Versuche, keine Schleife. Auf einem ausgelasteten Rechner kommt jeder
        // Versuch spaeter dran, es passen weniger in die Frist: dann mindestens 2 (die Obergrenze bleibt)
        #expect(n >= Int(Zeitmessung.grenze(4, unterLast: 2)) && n <= 8, "\(n) Versuche, \(Zeitmessung.lastText)")
        #expect(netz.aktuell.aufgegeben == 1)
    }

    @Test("Abbruch zaehlt nicht als voruebergehend")
    func abbruch() {
        #expect(!NetzWiederverbindung.voruebergehend(CancellationError()))
        #expect(!NetzWiederverbindung.voruebergehend(URLError(.cancelled)))
        #expect(NetzWiederverbindung.voruebergehend(URLError(.networkConnectionLost)))
        #expect(NetzWiederverbindung.voruebergehend(URLError(.timedOut)))
    }
}
