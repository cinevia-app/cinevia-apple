import Foundation
import Testing
@testable import CineviaEngine

/// Target of the proxy as a URLProtocol: remembers the request, answers with 206 and a part
final class ProxyTarget: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var watched: [URLRequest] = []
    static let lock = NSLock()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.withLock { Self.watched.append(request) }
        let body = Data("segment-data".utf8)
        let r = HTTPURLResponse(url: request.url!, statusCode: 206, httpVersion: "HTTP/1.1",
                                headerFields: ["Content-Type": "video/mp4", "Content-Range": "bytes 0-12/100"])!
        client?.urlProtocol(self, didReceive: r, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Suite("HLS proxy", .serialized)
struct HLSProxyTests {
    @Test func parsesRequest() {
        let a = HLSProxy.parse("GET /api/v2/files/d1/hls/v-3.m4s?access=x HTTP/1.1\r\nHost: 127.0.0.1\r\nrange: bytes=0-99")
        #expect(a == .init(method: "GET", path: "/api/v2/files/d1/hls/v-3.m4s?access=x", range: "bytes=0-99"))
        #expect(HLSProxy.parse("Unsinn") == nil)
    }

    @Test func forwardsWithTokenAndRange() async throws {
        let k = URLSessionConfiguration.ephemeral
        k.protocolClasses = [ProxyTarget.self]
        let v = try HLSProxy(target: URL(string: "https://server.local:48443/api/v2/titles")!, header: ["Authorization": "Bearer t"],
                                  session: URLSession(configuration: k))
        try await v.start()
        defer { v.stop() }
        #expect(v.port > 0)
        let local = v.local(URL(string: "https://server.local:48443/api/v2/files/d1/hls/master.m3u8?playlist=800")!)
        #expect(local.absoluteString == "http://127.0.0.1:\(v.port)/api/v2/files/d1/hls/master.m3u8?playlist=800")
        var r = URLRequest(url: local)
        r.setValue("bytes=0-12", forHTTPHeaderField: "Range")
        let (d, response) = try await URLSession(configuration: .ephemeral).data(for: r)
        #expect((response as? HTTPURLResponse)?.statusCode == 206)
        #expect((response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Range") == "bytes 0-12/100")
        #expect(String(decoding: d, as: UTF8.self) == "segment-data")
        let g = ProxyTarget.lock.withLock { ProxyTarget.watched.last }
        #expect(g?.url?.absoluteString == "https://server.local:48443/api/v2/files/d1/hls/master.m3u8?playlist=800")
        #expect(g?.value(forHTTPHeaderField: "Authorization") == "Bearer t")
        #expect(g?.value(forHTTPHeaderField: "Range") == "bytes=0-12")
        // Second request on the same connection (keep-alive)
        let (d2, _) = try await URLSession(configuration: .ephemeral).data(from: local)
        #expect(d2.count == 12)
    }
}
