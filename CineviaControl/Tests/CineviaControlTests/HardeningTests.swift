import CineviaMCP
import CineviaProtocol
import Foundation
import Testing
@testable import CineviaControl

@Suite("Hardening: rate limit, token renewal, resources")
@MainActor
struct HardeningTests {
    @Test("Throttle: search 150 ms, state 1/s, otherwise 20/s, separate per access grant")
    func throttle() {
        let d = Throttle()
        var t = Date(timeIntervalSince1970: 1000)
        d.now = { t }
        #expect(d.take(access: "a", tool: "search") == nil)
        #expect(d.take(access: "a", tool: "search") == nil)
        let w = d.take(access: "a", tool: "search")
        #expect(w != nil && abs(w! - 0.150) < 0.001)
        #expect(d.take(access: "b", tool: "search") == nil)
        t += 0.151
        #expect(d.take(access: "a", tool: "search") == nil)
        _ = d.take(access: "a", tool: "get_state")
        _ = d.take(access: "a", tool: "get_state")
        #expect(d.take(access: "a", tool: "get_state").map { abs($0 - 1) < 0.001 } == true)
        for _ in 0..<20 { #expect(d.take(access: "a", tool: "list_tracks") == nil) }
        #expect(d.take(access: "a", tool: "list_chapters") != nil)
        t += 0.051
        #expect(d.take(access: "a", tool: "list_chapters") == nil)
    }

    @Test("REST 429 with Retry-After, MCP error -32015 with retry_after_ms")
    func rateLimited() async throws {
        let d = try Probe.service()
        for _ in 0..<2 { #expect(await d.process(request("GET", "/api/v2/state"), loopback).status == 200) }
        let a = await d.process(request("GET", "/api/v2/state"), loopback)
        #expect(a.status == 429)
        #expect(a.headerLine("Retry-After") == "1")
        #expect(a.json["code"]?.text == "too_many_calls")
        let m = MCPClient(d)
        let r = await m.tool("get_state")
        #expect(r["error"]?["code"]?.whole == InHouseCode.rateLimited)
        #expect((r["error"]?["data"]?["retry_after_ms"]?.whole ?? 0) > 0)
    }

    @Test("POST /tokens/renew: new token, same role, the old one stops working")
    func renew() async throws {
        let d = try Probe.service(role: .read)
        let a = await d.process(request("POST", "/api/v2/tokens/renew"), loopback)
        #expect(a.status == 200)
        let new = try #require(a.json["token"]?.text)
        #expect(new != "test-token")
        #expect(a.json["access_grant"]?["role"]?.text == "read")
        #expect(await d.process(request("GET", "/api/v2/device"), loopback).status == 401)
        #expect(await d.process(request("GET", "/api/v2/device", token: new), loopback).status == 200)
    }

    @Test("Resources: list, template, read state/view/search, unknown URI")
    func resources() async throws {
        let d = try Probe.service()
        let m = MCPClient(d)
        let l = await m.call("resources/list")
        #expect(l["result"]?["resources"]?.list?.compactMap { $0["uri"]?.text } == ["control://state", "control://view"])
        let v = await m.call("resources/templates/list")
        #expect(v["result"]?["resourceTemplates"]?.list?.first?["uriTemplate"]?.text == "control://catalog/search{?text,limit}")
        for uri in ["control://state", "control://view", "control://catalog/search?text=a&limit=3"] {
            let r = await m.call("resources/read", ["uri": .text(uri)])
            let text = r["result"]?["contents"]?.list?.first?["text"]?.text
            #expect(text.flatMap { try? JSONValue.readInto(Data($0.utf8)) }?.object != nil, "\(uri): \(r.jsonText())")
        }
        let f = await m.call("resources/read", ["uri": "control://does-not-exist"])
        #expect(f["error"] != nil)
    }
}
