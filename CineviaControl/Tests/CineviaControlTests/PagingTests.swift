import CineviaProtocol
import Foundation
import Testing
@testable import CineviaControl

/// Build 12 (Engine task 47): the cockpit page from the app, only when the app supplies pages (test mode).
@MainActor
@Suite("Pages under /cockpit/")
struct PagingTests {
    static func withPages() throws -> ControlService {
        var k = Probe.configuration()
        k.pages = ["index.html": ControlPage(mime: "text/html; charset=utf-8", text: "<!doctype html><title>x</title>"),
                    "cockpit.js": ControlPage(mime: "text/javascript; charset=utf-8", text: "1")]
        return try Probe.service(configuration: k)
    }

    @Test("Without pages (customer build): /cockpit/ does not exist, the own origin stays rejected")
    func without() async throws {
        let d = try Probe.service()
        #expect(await d.process(request("GET", "/cockpit/", token: nil), loopback).status == 404)
        let a = await d.process(request("GET", "/api/v2/state", header: ["origin": "http://127.0.0.1:47811"]), loopback)
        #expect(a.status == 403)
        #expect(a.json["code"]?.text == "origin_rejected")
    }

    @Test("With pages: page without token, with CSP and no embedding; unknown file 404, POST 405, /cockpit redirects")
    func page() async throws {
        let d = try Self.withPages()
        let a = await d.process(request("GET", "/cockpit/", token: nil), loopback)
        #expect(a.status == 200)
        #expect(a.headerLine("Content-Type") == "text/html; charset=utf-8")
        #expect(a.headerLine("Content-Security-Policy")?.contains("default-src 'none'") == true)
        #expect(a.headerLine("Content-Security-Policy")?.contains("frame-ancestors 'none'") == true)
        #expect(a.headerLine("X-Frame-Options") == "DENY")
        #expect(a.headerLine("Referrer-Policy") == "no-referrer")
        #expect(a.headerLine("Cache-Control") == "no-store")
        #expect(a.body.map { String(decoding: $0, as: UTF8.self) }?.hasPrefix("<!doctype html>") == true)
        #expect(await d.process(request("GET", "/cockpit/cockpit.js?x=1", token: nil), loopback).headerLine("Content-Type") == "text/javascript; charset=utf-8")
        #expect(await d.process(request("GET", "/cockpit/../api/v2/state", token: nil), loopback).status == 404)
        #expect(await d.process(request("GET", "/cockpit/missing.js", token: nil), loopback).status == 404)
        #expect(await d.process(request("POST", "/cockpit/", token: nil), loopback).status == 405)
        let scheduled_at = await d.process(request("GET", "/cockpit", token: nil), loopback)
        #expect(scheduled_at.status == 308)
        #expect(scheduled_at.headerLine("Location") == "/cockpit/")
    }

    @Test("With pages: only the origin of the addressed host is allowed, the token stays required")
    func origin() async throws {
        let d = try Self.withPages()
        let own = await d.process(request("GET", "/api/v2/state", header: ["origin": "http://127.0.0.1:47811"]), loopback)
        #expect(own.status == 200)
        // Other port, other scheme, foreign site: rejected
        for o in ["http://127.0.0.1:9999", "https://127.0.0.1:47811", "http://evil.example", "null"] {
            #expect(await d.process(request("GET", "/api/v2/state", header: ["origin": o]), loopback).status == 403)
        }
        #expect(await d.process(request("GET", "/api/v2/state", token: nil, header: ["origin": "http://127.0.0.1:47811"]), loopback).status == 401)
        #expect(await d.process(request("POST", "/mcp", header: ["origin": "http://evil.example"]), loopback).status == 403)
    }
}
