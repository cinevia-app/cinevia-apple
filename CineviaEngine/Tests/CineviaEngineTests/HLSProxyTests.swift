import Foundation
import Network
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

    /// Sends `line` as it is (URLSession would tidy up the path) and returns the status line
    static func raw(_ line: String, port: UInt16) async throws -> String {
        let c = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        c.start(queue: DispatchQueue(label: "proxy.test"))
        defer { c.cancel() }
        return try await withCheckedThrowingContinuation { k in
            c.send(content: Data("\(line)\r\nHost: 127.0.0.1\r\n\r\n".utf8), completion: .contentProcessed { _ in })
            c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { d, _, _, e in
                if let d { k.resume(returning: String(decoding: d, as: UTF8.self).components(separatedBy: "\r\n")[0]) }
                else { k.resume(throwing: e ?? NWError.posix(.ECONNRESET)) }
            }
        }
    }

    @Test("NET-011: the token never goes to another host", arguments: [
        "//evil.example/x", "///evil.example/x", "/\\evil.example/x", "\\\\evil.example/x", "//server.local:1/x", "//server.local/x", "//user@server.local:48443/x",
        "https://evil.example/x"])
    func foreignHostRejected(path: String) async throws {
        let k = URLSessionConfiguration.ephemeral
        k.protocolClasses = [ProxyTarget.self]
        let v = try HLSProxy(target: URL(string: "https://server.local:48443/api/v2/titles")!, header: ["Authorization": "Bearer t"],
                             session: URLSession(configuration: k))
        try await v.start()
        defer { v.stop() }
        let before = ProxyTarget.lock.withLock { ProxyTarget.watched.count }
        let status = try await Self.raw("GET \(path) HTTP/1.1", port: UInt16(v.port))
        #expect(status.hasPrefix("HTTP/1.1 400"), "\(status)")
        let sent = ProxyTarget.lock.withLock { Array(ProxyTarget.watched.dropFirst(before)) }
        #expect(sent.isEmpty, "\(sent.map { "\($0.url?.absoluteString ?? "-") with \($0.value(forHTTPHeaderField: "Authorization") ?? "no token")" })")
        // A path with a query and escapes still works
        #expect(try await Self.raw("GET /api/v2/files/d1/hls/a%2Fb.m4s?x=//y HTTP/1.1", port: UInt16(v.port)).hasPrefix("HTTP/1.1 206"))
    }
}
