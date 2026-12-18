import CineviaMCP
import CineviaProtocol
import Foundation
import Testing
@testable import CineviaControl

@MainActor
@Suite("REST and MCP from the same catalog")
struct RESTAndMCPTests {
    @Test("One command, two ways: REST and MCP return the same")
    func equal() async throws {
        let app = AppMock()
        let d = try Probe.service(app: app)
        _ = await d.process(request("POST", "/api/v2/playback", json: ["address": "/a.mkv"]), loopback)
        let rest = await d.process(request("POST", "/api/v2/commands", json: ["command": "relative", "seconds": 30]), loopback)
        #expect(rest.status == 200)
        #expect(rest.json["state"]?["position"]?.number == 30)
        let m = MCPClient(d)
        let e = await m.tool("control_playback", ["command": "relative", "seconds": 30])
        #expect(e["result"]?["structuredContent"]?["state"]?["position"]?.number == 60)
        #expect(app.position == 60)
    }

    @Test("Query parameters by schema type, path parameters, 405 with Allow, 404")
    func rest() async throws {
        let app = AppMock()
        app.last = ["/movies/a.mkv", "/movies/b.mkv", "/musik/c.mka"]
        let d = try Probe.service(app: app)
        let s = await d.process(request("GET", "/api/v2/search?text=movies&limit=1"), loopback)
        #expect(s.status == 200)
        #expect(s.json["results"]?.list?.count == 1)
        let wrong = await d.process(request("GET", "/api/v2/search?limit=many"), loopback)
        #expect(wrong.status == 400)
        let m = await d.process(request("PUT", "/api/v2/state"), loopback)
        #expect(m.status == 405)
        #expect(m.headerLine("Allow") == "GET")
        #expect(await d.process(request("GET", "/api/v2/doesnotexist"), loopback).status == 404)
        let z = d.accessGrants.all[0]
        let (_, _) = try d.accessGrants.new(name: "Weg", role: .read, validFor: nil, origin: "start", token: "mode")
        let method = d.accessGrants.all.first { $0.name == "Weg" }!
        let w = await d.process(request("DELETE", "/api/v2/access-grants/\(method.id)"), loopback)
        #expect(w.status == 200)
        #expect(w.json["id"]?.text == method.id)
        #expect(d.accessGrants.all.map(\.id) == [z.id])
    }

    @Test("Domain errors: REST status from ControlError, MCP isError with message")
    func failure() async throws {
        let d = try Probe.service()
        let r = await d.process(request("POST", "/api/v2/commands", json: ["command": "pause"]), loopback)
        #expect(r.status == 409)
        #expect(r.json["code"]?.text == "nothing_playing")
        let m = MCPClient(d)
        let e = await m.tool("control_playback", ["command": "pause"])
        #expect(e["result"]?["isError"]?.bool == true)
        let sources = await d.process(request("POST", "/api/v2/playback", json: ["address": "/a", "title_id": "t"]), loopback)
        #expect(sources.status == 422)
        let control = await d.process(request("PATCH", "/api/v2/settings", json: ["name": "control.lan", "value": true]), loopback)
        #expect(control.status == 403)
        #expect(control.json["code"]?.text == "app_only")
    }

    @Test("Screenshot: REST returns image/png, MCP base64")
    func image() async throws {
        let d = try Probe.service()
        let r = await d.process(request("GET", "/api/v2/screenshot"), loopback)
        #expect(r.status == 200)
        #expect(r.headerLine("Content-Type") == "image/png")
        #expect(r.body?.prefix(4) == Data([0x89, 0x50, 0x4E, 0x47]))
        let e = await MCPClient(d).tool("screenshot")
        #expect(e["result"]?["structuredContent"]?["mime"]?.text == "image/png")
    }

    @Test("get_view_image: REST image/png with link and screen in the headers, MCP with link")
    func viewImage() async throws {
        let d = try Probe.service()
        let r = await d.process(request("GET", "/api/v2/view/image?max_width=64&pixel=true"), loopback)
        #expect(r.status == 200)
        #expect(r.headerLine("Content-Type") == "image/png")
        #expect(r.headerLine("X-View-Link") == "mock://selection")
        #expect(r.headerLine("X-Screen") == "selection")
        let e = await MCPClient(d).tool("get_view_image", ["max_height": 100])
        #expect(e["result"]?["structuredContent"]?["link"]?.text == "mock://selection")
        // MCP: the PNG as its own image content (core, mcp.md 6.3), base64 stays in structuredContent
        let content = e["result"]?["content"]?.list ?? []
        let image = content.first { $0["type"]?.text == "image" }
        #expect(image?["mimeType"]?.text == "image/png")
        let png = image?["data"]?.text.flatMap { Data(base64Encoded: $0) }
        #expect(png?.prefix(4) == Data([0x89, 0x50, 0x4E, 0x47]))
        #expect(image?["data"]?.text == e["result"]?["structuredContent"]?["png_base64"]?.text)
        let photo = await MCPClient(d).tool("screenshot", [:])
        #expect(photo["result"]?["content"]?.list?.contains { $0["type"]?.text == "image" } == true)
    }

    @Test("Offset: PATCH sets, GET reads, outside ±5000 is 400, empty is 400")
    func offset() async throws {
        let d = try Probe.service()
        let r = await d.process(request("PATCH", "/api/v2/playback/offset", json: ["audio_ms": 120]), loopback)
        #expect(r.status == 200)
        #expect(r.json["audio_ms"]?.whole == 120 && r.json["subtitle_ms"]?.whole == 0 && r.json["saved"]?.bool == true)
        let g = await d.process(request("GET", "/api/v2/playback/offset"), loopback)
        #expect(g.json["audio_ms"]?.whole == 120 && g.json["step_ms"]?.whole == 10)
        let gross = await d.process(request("PATCH", "/api/v2/playback/offset", json: ["subtitle_ms": 6000]), loopback)
        #expect(gross.status == 400)
        let empty = await d.process(request("PATCH", "/api/v2/playback/offset", json: [:]), loopback)
        #expect(empty.status == 400)
        let m = await MCPClient(d).tool("set_offset", ["subtitle_ms": -300])
        #expect(m["result"]?["structuredContent"]?["subtitle_ms"]?.whole == -300)
    }

    @Test("Subtitle style: layers playback > setting > system, color names, validation")
    func subtitleAppearance() async throws {
        let d = try Probe.service()
        let g = await d.process(request("GET", "/api/v2/subtitles/style"), loopback)
        #expect(g.json["effective"]?["color"]?.text == "#FFFFFF" && g.json["source"]?["color"]?.text == "system")
        let e = await d.process(request("PATCH", "/api/v2/subtitles/style", json: ["size": 1.4, "persistent": true]), loopback)
        #expect(e.json["effective"]?["size"]?.number == 1.4 && e.json["source"]?["size"]?.text == "setting")
        let w = await d.process(request("PATCH", "/api/v2/subtitles/style", json: ["color": "yellow", "position": "top", "size": 0.8]), loopback)
        #expect(w.json["effective"]?["color"]?.text == "#FFE600" && w.json["source"]?["size"]?.text == "playback")
        #expect(w.json["setting"]?["size"]?.number == 1.4)
        let z = await d.process(request("PATCH", "/api/v2/subtitles/style", json: ["size": "system"]), loopback)
        #expect(z.json["effective"]?["size"]?.number == 1.4)
        for wrong: JSONValue in [["size": 3], ["color": "purple"], ["background": "colorful"], ["unknown": 1], [:]] {
            let f = await d.process(request("PATCH", "/api/v2/subtitles/style", json: wrong), loopback)
            #expect(f.status == 400, "\(wrong)")
        }
    }

    @Test("Sleep timer: exactly one of minutes, until, off")
    func sleepTimer() async throws {
        let d = try Probe.service()
        let r = await d.process(request("POST", "/api/v2/sleep-timer", json: ["minutes": 30]), loopback)
        #expect(r.status == 200 && r.json["active"]?.bool == true && r.json["kind"]?.text == "minutes")
        let two = await d.process(request("POST", "/api/v2/sleep-timer", json: ["minutes": 30, "off": true]), loopback)
        #expect(two.status == 400)
        let wrong = await d.process(request("POST", "/api/v2/sleep-timer", json: ["until": "tomorrow"]), loopback)
        #expect(wrong.status == 400)
        let off = await d.process(request("POST", "/api/v2/sleep-timer", json: ["off": true]), loopback)
        #expect(off.json["active"]?.bool == false)
        let g = await d.process(request("GET", "/api/v2/sleep-timer"), loopback)
        #expect(g.status == 200)
    }

    @Test("picture in picture: without playback 409, otherwise on and off, empty body 400")
    func pictureInPicture() async throws {
        let d = try Probe.service()
        let g = await d.process(request("GET", "/api/v2/picture-in-picture"), loopback)
        #expect(g.status == 200 && g.json["supported"]?.bool == true && g.json["possible"]?.bool == false)
        let early = await d.process(request("PATCH", "/api/v2/picture-in-picture", json: ["on": true]), loopback)
        #expect(early.status == 409)
        let empty = await d.process(request("PATCH", "/api/v2/picture-in-picture", json: [:]), loopback)
        #expect(empty.status == 400)
        _ = await d.process(request("POST", "/api/v2/playback", json: ["address": "https://example.org/a.mkv"]), loopback)
        let on = await d.process(request("PATCH", "/api/v2/picture-in-picture", json: ["on": true, "automatic": false]), loopback)
        #expect(on.status == 200 && on.json["active"]?.bool == true && on.json["automatic"]?.bool == false)
    }

    @Test("open_link leads to the view, wrong scheme 400")
    func linkOpens() async throws {
        let d = try Probe.service()
        let r = await d.process(request("POST", "/api/v2/link", json: ["url": "mock://settings"]), loopback)
        #expect(r.status == 200)
        #expect(r.json["screen"]?.text == "settings")
        let f = await d.process(request("POST", "/api/v2/link", json: ["url": "https://example.org"]), loopback)
        #expect(f.status == 400)
    }

    @Test("If the app stalls, -32011 comes after the deadline")
    func attached() async throws {
        let w = ControlTool(name: "attached", title: "h", description: "h", level: .read, output: [:], route: Route("GET", "/h"),
                               deadline: .milliseconds(200)) { _ in
            try await Task.sleep(for: .seconds(5))
            return ToolResult(text: "never")
        }
        let z = AccessGrant(id: "z", name: "t", role: .read, created: Date(), expiry: nil, origin: "start", salt: Data(), checksum: Data())
        let start = ContinuousClock.now
        do {
            _ = try await Caller.$current.withValue(Caller(access: z, address: nil, method: "test")) { try await w.runFrom([:]) }
            Issue.record("no deadline")
        } catch let f as RPCError {
            #expect(f.code == InHouseCode.appStalled)
        }
        #expect(ContinuousClock.now - start < .seconds(2))
    }

    @Test("Modern era (2026-07-28) without session")
    func modern() async throws {
        let d = try Probe.service()
        let a = request("POST", "/mcp", json: [
            "jsonrpc": "2.0", "id": 7, "method": "tools/call",
            "params": ["name": "get_state", "arguments": [:],
                       "_meta": ["io.modelcontextprotocol/protocolVersion": "2026-07-28", "io.modelcontextprotocol/clientCapabilities": [:]]],
        ], header: ["mcp-protocol-version": "2026-07-28", "mcp-method": "tools/call", "mcp-name": "get_state"])
        let r = await d.process(a, loopback)
        #expect(r.status == 200)
        #expect(r.json["result"]?["structuredContent"]?["status"]?.text == "empty")
    }
}

@MainActor
@Suite("Golden tools/list")
struct GoldenTests {
    static let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Golden/tools-list.json")

    /// Rewrite after an intended change to the catalog:
    ///     CONTROL_GOLDEN_NEW=1 swift test --filter Golden
    @Test("tools/list is byte-identical to Golden/tools-list.json")
    func golden() async throws {
        let actual = await Probe.toolList(try Probe.service())
        if ProcessInfo.processInfo.environment["CONTROL_GOLDEN_NEW"] == "1" {
            try actual.write(to: Self.file, atomically: true, encoding: .utf8)
            return
        }
        let expected = try String(contentsOf: Self.file, encoding: .utf8)
        if actual != expected {
            let a = try JSONValue.readInto(Data(actual.utf8)), b = try JSONValue.readInto(Data(expected.utf8))
            Issue.record("tools/list differs: \(a.deviation(from: b) ?? "formatting"). Intended? CONTROL_GOLDEN_NEW=1 swift test --filter Golden")
        }
    }
}
