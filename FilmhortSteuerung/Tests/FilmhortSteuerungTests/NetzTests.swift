import FilmhortMCP
import FilmhortProtokoll
import Foundation
import Network
import Testing
@testable import FilmhortSteuerung

/// Echte Listener auf freien Ports: HTTP auf 127.0.0.1 und HTTPS mit festgenageltem Fingerabdruck.
@MainActor
@Suite("Netz", .serialized)
struct NetzTests {
    final class Nagel: NSObject, URLSessionDelegate, @unchecked Sendable {
        let fingerabdruck: String
        init(_ f: String) { fingerabdruck = f }

        func urlSession(_ s: URLSession, didReceive c: URLAuthenticationChallenge,
                        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            guard let trust = c.protectionSpace.serverTrust,
                  let kette = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let blatt = kette.first else {
                return completionHandler(.cancelAuthenticationChallenge, nil)
            }
            let der = SecCertificateCopyData(blatt) as Data
            if SelbstSigniertesZertifikat.fingerabdruck(der) == fingerabdruck {
                completionHandler(.useCredential, URLCredential(trust: trust))
            } else {
                completionHandler(.cancelAuthenticationChallenge, nil)
            }
        }
    }

    func roh(_ port: UInt16, _ text: String) async throws -> String {
        let c = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        let q = DispatchQueue(label: "test")
        c.start(queue: q)
        defer { c.cancel() }
        return try await withCheckedThrowingContinuation { k in
            c.send(content: Data(text.utf8), completion: .contentProcessed { _ in })
            var gesammelt = Data()
            func lies() {
                c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { d, _, fertig, f in
                    if let d { gesammelt.append(d) }
                    if fertig || f != nil { k.resume(returning: String(decoding: gesammelt, as: UTF8.self)) } else { lies() }
                }
            }
            lies()
        }
    }

    @Test("HTTP: Keep-Alive, Grenzen fuer Kopf und Koerper, chunked abgelehnt")
    func http() async throws {
        let d = try Probe.dienst()
        try await d.starte()
        defer { d.stoppe() }
        let port = try #require(d.zustand.loopbackPort)
        let zwei = try await roh(port, "GET /api/v1/gesundheit HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\nGET /api/v1/zustand HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer test-token\r\nConnection: close\r\n\r\n")
        #expect(zwei.components(separatedBy: "HTTP/1.1 200 OK").count == 3, "\(zwei)")
        let gross = try await roh(port, "GET / HTTP/1.1\r\nHost: 127.0.0.1\r\nX-A: \(String(repeating: "a", count: 20_000))\r\n\r\n")
        #expect(gross.hasPrefix("HTTP/1.1 431"))
        let koerper = try await roh(port, "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: 2000000\r\n\r\n")
        #expect(koerper.hasPrefix("HTTP/1.1 413"))
        let chunked = try await roh(port, "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n")
        #expect(chunked.hasPrefix("HTTP/1.1 501"))
        let doppelt = try await roh(port, "GET /api/v1/gesundheit HTTP/1.1\r\nHost: 127.0.0.1\r\nHost: evil.example\r\n\r\n")
        #expect(doppelt.hasPrefix("HTTP/1.1 400"))
    }

    /// Lauf AQ (26.11.2026): auf tvOS kam `X-Content-Type-Options` bei der Cockpit-Seite doppelt (aus `SteuerSeite.kopf`
    /// und noch einmal beim Senden). Jetzt auf der Leitung genau einmal, bei Seiten wie bei der API.
    @Test("X-Content-Type-Options genau einmal, Seite und API")
    func nosniffEinmal() async throws {
        let d = try SeitenTests.mitSeiten()
        try await d.starte()
        defer { d.stoppe() }
        let port = try #require(d.zustand.loopbackPort)
        for pfad in ["/cockpit/", "/api/v1/gesundheit"] {
            let a = try await roh(port, "GET \(pfad) HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n")
            let kopf = a.components(separatedBy: "\r\n\r\n").first ?? ""
            let n = kopf.components(separatedBy: "\r\n").filter { $0.lowercased().hasPrefix("x-content-type-options:") }.count
            #expect(n == 1, "\(pfad): \(n)x in \(kopf)")
        }
    }

    @Test("MCP ueber HTTP mit SSE-Antwort (chunked)")
    func sse() async throws {
        let d = try Probe.dienst()
        try await d.starte()
        defer { d.stoppe() }
        let port = try #require(d.zustand.loopbackPort)
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/mcp")!)
        r.httpMethod = "POST"
        r.setValue("Bearer test-token", forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        r.setValue("2026-07-28", forHTTPHeaderField: "MCP-Protocol-Version")
        r.setValue("tools/list", forHTTPHeaderField: "Mcp-Method")
        let n: JSONWert = ["jsonrpc": "2.0", "id": 1, "method": "tools/list",
                           "params": ["_meta": ["io.modelcontextprotocol/protocolVersion": "2026-07-28", "io.modelcontextprotocol/clientCapabilities": [:]]]]
        r.httpBody = n.daten()
        let (daten, antwort) = try await URLSession.shared.data(for: r)
        #expect((antwort as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type") == "text/event-stream")
        let text = String(decoding: daten, as: UTF8.self)
        #expect(text.contains("event: message"))
        #expect(text.contains("zustand_lesen"))
    }

    @Test("HTTPS im LAN-Listener mit festgenageltem Fingerabdruck; falscher Fingerabdruck scheitert")
    func https() async throws {
        let d = try Probe.dienst(konfiguration: Probe.konfiguration(loopbackPort: nil, lanPort: 0))
        try await d.starte()
        defer { d.stoppe() }
        let port = try #require(d.zustand.lanPort)
        let fp = try #require(d.zustand.fingerabdruck)
        #expect(d.bonjourTXT()["fingerprint"] == fp)
        #expect(d.bonjourTXT()["tls"] == "1")
        var r = URLRequest(url: URL(string: "https://127.0.0.1:\(port)/api/v1/zustand")!)
        r.setValue("Bearer test-token", forHTTPHeaderField: "Authorization")
        let s = URLSession(configuration: .ephemeral, delegate: Nagel(fp), delegateQueue: nil)
        let (daten, antwort) = try await s.data(for: r)
        #expect((antwort as? HTTPURLResponse)?.statusCode == 200)
        #expect(try JSONWert.lies(daten)["status"]?.text == "leer")
        let falsch = URLSession(configuration: .ephemeral, delegate: Nagel(String(repeating: "0", count: 64)), delegateQueue: nil)
        await #expect(throws: (any Error).self) { _ = try await falsch.data(for: r) }
    }
}

@Suite("Zertifikat")
struct ZertifikatTests {
    @Test("SecCertificate liest es, SAN und Fingerabdruck stimmen, Identitaet passt")
    func zertifikat() throws {
        let t = TLSIdentitaet(ablage: SpeicherAblage(), organisation: "Test")
        let g = try t.ladeOderErzeuge(dnsNamen: ["wohnzimmer.local"], ipAdressen: ["192.168.1.20", "::1"])
        let c = try #require(SecCertificateCreateWithData(nil, g.info.der as CFData))
        #expect((SecCertificateCopySubjectSummary(c) as String?)?.contains("Test") == true)
        #expect(g.info.fingerabdruck.count == 64)
        #expect(g.info.pem.hasPrefix("-----BEGIN CERTIFICATE-----"))
        // Zweites Laden: derselbe Fingerabdruck, kein neues Zertifikat.
        #expect(try t.ladeOderErzeuge(dnsNamen: [], ipAdressen: []).info.fingerabdruck == g.info.fingerabdruck)
        #expect(try t.erneuere(dnsNamen: ["a.local"], ipAdressen: []).info.fingerabdruck != g.info.fingerabdruck)
    }
}
