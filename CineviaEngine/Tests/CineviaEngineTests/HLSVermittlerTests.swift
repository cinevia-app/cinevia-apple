import Foundation
import Testing
@testable import CineviaEngine

/// Ziel des Vermittlers als URLProtocol: merkt sich die Anfrage, antwortet mit 206 und einem Teil
final class VermittlerZiel: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var gesehen: [URLRequest] = []
    static let lock = NSLock()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.withLock { Self.gesehen.append(request) }
        let body = Data("segment-daten".utf8)
        let r = HTTPURLResponse(url: request.url!, statusCode: 206, httpVersion: "HTTP/1.1",
                                headerFields: ["Content-Type": "video/mp4", "Content-Range": "bytes 0-12/100"])!
        client?.urlProtocol(self, didReceive: r, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Suite("HLS-Vermittler", .serialized)
struct HLSVermittlerTests {
    @Test func zerlegtAnfrage() {
        let a = HLSVermittler.zerlege("GET /api/v1/dateien/d1/hls/v-3.m4s?zugang=x HTTP/1.1\r\nHost: 127.0.0.1\r\nrange: bytes=0-99")
        #expect(a == .init(methode: "GET", pfad: "/api/v1/dateien/d1/hls/v-3.m4s?zugang=x", range: "bytes=0-99"))
        #expect(HLSVermittler.zerlege("Unsinn") == nil)
    }

    @Test func reichtWeiterMitTokenUndRange() async throws {
        let k = URLSessionConfiguration.ephemeral
        k.protocolClasses = [VermittlerZiel.self]
        let v = try HLSVermittler(ziel: URL(string: "https://server.local:48443/api/v1/titel")!, kopf: ["Authorization": "Bearer t"],
                                  sitzung: URLSession(configuration: k))
        try await v.starten()
        defer { v.beenden() }
        #expect(v.port > 0)
        let lokal = v.lokal(URL(string: "https://server.local:48443/api/v1/dateien/d1/hls/master.m3u8?playlist=800")!)
        #expect(lokal.absoluteString == "http://127.0.0.1:\(v.port)/api/v1/dateien/d1/hls/master.m3u8?playlist=800")
        var r = URLRequest(url: lokal)
        r.setValue("bytes=0-12", forHTTPHeaderField: "Range")
        let (d, antwort) = try await URLSession(configuration: .ephemeral).data(for: r)
        #expect((antwort as? HTTPURLResponse)?.statusCode == 206)
        #expect((antwort as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Range") == "bytes 0-12/100")
        #expect(String(decoding: d, as: UTF8.self) == "segment-daten")
        let g = VermittlerZiel.lock.withLock { VermittlerZiel.gesehen.last }
        #expect(g?.url?.absoluteString == "https://server.local:48443/api/v1/dateien/d1/hls/master.m3u8?playlist=800")
        #expect(g?.value(forHTTPHeaderField: "Authorization") == "Bearer t")
        #expect(g?.value(forHTTPHeaderField: "Range") == "bytes=0-12")
        // Zweite Anfrage auf derselben Verbindung (Keep-Alive)
        let (d2, _) = try await URLSession(configuration: .ephemeral).data(from: lokal)
        #expect(d2.count == 13)
    }
}
