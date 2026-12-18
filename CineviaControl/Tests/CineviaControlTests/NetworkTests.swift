import CineviaMCP
import CineviaProtocol
import Foundation
import Network
import Testing
@testable import CineviaControl

/// Real listeners on free ports: HTTP on 127.0.0.1 and HTTPS with a pinned fingerprint.
@MainActor
@Suite("Network", .serialized)
struct NetworkTests {
    final class CertificatePinner: NSObject, URLSessionDelegate, @unchecked Sendable {
        let fingerprint: String
        init(_ f: String) { fingerprint = f }

        func urlSession(_ s: URLSession, didReceive c: URLAuthenticationChallenge,
                        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            guard let trust = c.protectionSpace.serverTrust,
                  let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let sheet = chain.first else {
                return completionHandler(.cancelAuthenticationChallenge, nil)
            }
            let asn1 = SecCertificateCopyData(sheet) as Data
            if SelfSignedCertificate.fingerprint(asn1) == fingerprint {
                completionHandler(.useCredential, URLCredential(trust: trust))
            } else {
                completionHandler(.cancelAuthenticationChallenge, nil)
            }
        }
    }

    func raw(_ port: UInt16, _ text: String) async throws -> String {
        let c = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        let q = DispatchQueue(label: "test")
        c.start(queue: q)
        defer { c.cancel() }
        return try await withCheckedThrowingContinuation { k in
            c.send(content: Data(text.utf8), completion: .contentProcessed { _ in })
            var collected = Data()
            func readInto() {
                c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { d, _, done, f in
                    if let d { collected.append(d) }
                    if done || f != nil { k.resume(returning: String(decoding: collected, as: UTF8.self)) } else { readInto() }
                }
            }
            readInto()
        }
    }

    @Test("HTTP: keep-alive, limits for header and body, chunked rejected")
    func http() async throws {
        let d = try Probe.service()
        try await d.start()
        defer { d.stop() }
        let port = try #require(d.state.loopbackPort)
        let two = try await raw(port, "GET /api/v2/health HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\nGET /api/v2/state HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer test-token\r\nConnection: close\r\n\r\n")
        #expect(two.components(separatedBy: "HTTP/1.1 200 OK").count == 3, "\(two)")
        let gross = try await raw(port, "GET / HTTP/1.1\r\nHost: 127.0.0.1\r\nX-A: \(String(repeating: "a", count: 20_000))\r\n\r\n")
        #expect(gross.hasPrefix("HTTP/1.1 431"))
        let body = try await raw(port, "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: 2000000\r\n\r\n")
        #expect(body.hasPrefix("HTTP/1.1 413"))
        let chunked = try await raw(port, "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n")
        #expect(chunked.hasPrefix("HTTP/1.1 501"))
        let duplicate = try await raw(port, "GET /api/v2/health HTTP/1.1\r\nHost: 127.0.0.1\r\nHost: evil.example\r\n\r\n")
        #expect(duplicate.hasPrefix("HTTP/1.1 400"))
    }

    /// Run AQ (26.11.2026): on tvOS `X-Content-Type-Options` came twice on the cockpit page (from `ControlPage.header` and
    /// once more when sending). Now exactly once on the wire, for pages as for the API.
    @Test("X-Content-Type-Options exactly once, page and API")
    func nosniffOnce() async throws {
        let d = try PagingTests.withPages()
        try await d.start()
        defer { d.stop() }
        let port = try #require(d.state.loopbackPort)
        for path in ["/cockpit/", "/api/v2/health"] {
            let a = try await raw(port, "GET \(path) HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n")
            let header = a.components(separatedBy: "\r\n\r\n").first ?? ""
            let n = header.components(separatedBy: "\r\n").filter { $0.lowercased().hasPrefix("x-content-type-options:") }.count
            #expect(n == 1, "\(path): \(n)x in \(header)")
        }
    }

    @Test("MCP over HTTP with SSE answer (chunked)")
    func sse() async throws {
        let d = try Probe.service()
        try await d.start()
        defer { d.stop() }
        let port = try #require(d.state.loopbackPort)
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/mcp")!)
        r.httpMethod = "POST"
        r.setValue("Bearer test-token", forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        r.setValue("2026-07-28", forHTTPHeaderField: "MCP-Protocol-Version")
        r.setValue("tools/list", forHTTPHeaderField: "Mcp-Method")
        let n: JSONValue = ["jsonrpc": "2.0", "id": 1, "method": "tools/list",
                           "params": ["_meta": ["io.modelcontextprotocol/protocolVersion": "2026-07-28", "io.modelcontextprotocol/clientCapabilities": [:]]]]
        r.httpBody = n.data()
        let (data, response) = try await URLSession.shared.data(for: r)
        #expect((response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type") == "text/event-stream")
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains("event: message"))
        #expect(text.contains("get_state"))
    }

    @Test("HTTPS on the LAN listener with a pinned fingerprint; a wrong fingerprint fails")
    func https() async throws {
        let d = try Probe.service(configuration: Probe.configuration(loopbackPort: nil, lanPort: 0))
        try await d.start()
        defer { d.stop() }
        let port = try #require(d.state.lanPort)
        let fp = try #require(d.state.fingerprint)
        #expect(d.bonjourTXT()["fingerprint"] == fp)
        #expect(d.bonjourTXT()["tls"] == "1")
        var r = URLRequest(url: URL(string: "https://127.0.0.1:\(port)/api/v2/state")!)
        r.setValue("Bearer test-token", forHTTPHeaderField: "Authorization")
        let s = URLSession(configuration: .ephemeral, delegate: CertificatePinner(fp), delegateQueue: nil)
        let (data, response) = try await s.data(for: r)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        #expect(try JSONValue.readInto(data)["status"]?.text == "empty")
        let wrong = URLSession(configuration: .ephemeral, delegate: CertificatePinner(String(repeating: "0", count: 64)), delegateQueue: nil)
        await #expect(throws: (any Error).self) { _ = try await wrong.data(for: r) }
    }
}

@Suite("Certificate")
struct CertificateTests {
    @Test("SecCertificate reads it, SAN and fingerprint match, identity fits")
    func certificate() throws {
        let t = TLSIdentity(store: InMemoryStore(), organization: "Test")
        let g = try t.loadOrCreate(dnsNames: ["living_room.local"], ipAddresses: ["192.168.1.20", "::1"])
        let c = try #require(SecCertificateCreateWithData(nil, g.info.asn1 as CFData))
        #expect((SecCertificateCopySubjectSummary(c) as String?)?.contains("Test") == true)
        #expect(g.info.fingerprint.count == 64)
        #expect(g.info.pem.hasPrefix("-----BEGIN CERTIFICATE-----"))
        // Second load: the same fingerprint, no new certificate.
        #expect(try t.loadOrCreate(dnsNames: [], ipAddresses: []).info.fingerprint == g.info.fingerprint)
        #expect(try t.renew(dnsNames: ["a.local"], ipAddresses: []).info.fingerprint != g.info.fingerprint)
    }
}
