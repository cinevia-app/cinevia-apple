import CineviaMCP
import CineviaProtocol
import Foundation
import Testing
@testable import CineviaControl

/// Build 12 (Engine task 47): JPEG for screenshot/get_view_image, headers next to the image, frequent images only with
/// role control.
@MainActor
@Suite("Image: JPEG, headers, pacing per role")
struct ImageTests {
    @Test("format=jpeg: REST image/jpeg with duration and hint in the headers, PNG stays the default, unknown format 400")
    func jpeg() async throws {
        let d = try Probe.service()
        let j = await d.process(request("GET", "/api/v2/view/image?max_width=64&format=jpeg&quality=0.5"), loopback)
        #expect(j.status == 200)
        #expect(j.headerLine("Content-Type") == "image/jpeg")
        #expect(j.body?.prefix(3) == Data([0xFF, 0xD8, 0xFF]))
        #expect(j.headerLine("X-View-Link") == "mock://selection")
        #expect(j.headerLine("X-Image-Ms") == "0.1")
        #expect(j.headerLine("X-Image-Main-Thread-Ms") == "0.1")
        #expect(j.headerLine("X-Image-Parts") == "draw 0.1, video_buffer 0, rest 0; convert 0, scale 0, encode 0")
        #expect(j.headerLine("X-Image-Hint")?.hasPrefix("Mock (JPEG") == true)
        let p = await d.process(request("GET", "/api/v2/view/image?format=png"), loopback)
        #expect(p.headerLine("Content-Type") == "image/png")
        #expect(await d.process(request("GET", "/api/v2/view/image?format=gif"), loopback).status == 400)
        #expect(await d.process(request("GET", "/api/v2/view/image?format=jpeg&quality=2"), loopback).status == 400)
        let photo = await d.process(request("GET", "/api/v2/screenshot?format=jpeg"), loopback)
        #expect(photo.headerLine("Content-Type") == "image/jpeg")
        #expect(photo.headerLine("X-View-Link") == nil)
    }

    @Test("MCP: without format PNG as before; with format jpeg image content image/jpeg, mime says so")
    func mcp() async throws {
        let d = try Probe.service()
        let m = MCPClient(d)
        let old = await m.tool("get_view_image", [:])
        #expect(old["result"]?["structuredContent"]?["mime"]?.text == "image/png")
        let e = await m.tool("get_view_image", ["format": "jpeg"])
        #expect(e["result"]?["structuredContent"]?["mime"]?.text == "image/jpeg")
        let image = (e["result"]?["content"]?.list ?? []).first { $0["type"]?.text == "image" }
        #expect(image?["mimeType"]?.text == "image/jpeg")
        #expect(image?["data"]?.text == e["result"]?["structuredContent"]?["png_base64"]?.text)
    }

    @Test("FramePacer: ten images in 10 s, the eleventh waits until the first leaves the window; separate per access grant")
    func tick() {
        let t = FramePacer()
        var now = Date(timeIntervalSince1970: 1000)
        t.now = { now }
        for _ in 0 ..< 10 {
            #expect(t.take(access: "a") == nil)
            now += 0.5
        }
        // 5 s after the first: wait another 5 s
        let waitFor = t.take(access: "a")
        #expect(waitFor != nil && abs(waitFor! - 5) < 0.01)
        #expect(t.take(access: "b") == nil)
        now += 5.01
        #expect(t.take(access: "a") == nil)
        #expect(t.take(access: "a") != nil)
    }

    @Test("Role read via REST: the eleventh image in 10 s is 429 too_many_images with Retry-After; control and MCP are not limited")
    func role() async throws {
        let d = try Probe.service(role: .read)
        try d.accessGrants.new(name: "Control", role: .control, validFor: nil, origin: "start", token: "control")
        for i in 0 ..< 10 {
            let r = await d.process(request("GET", i % 2 == 0 ? "/api/v2/view/image" : "/api/v2/screenshot"), loopback)
            #expect(r.status == 200, "image \(i + 1)")
        }
        let tooMany = await d.process(request("GET", "/api/v2/view/image?format=jpeg"), loopback)
        #expect(tooMany.status == 429)
        #expect(tooMany.json["code"]?.text == "too_many_images")
        #expect((tooMany.headerLine("Retry-After").flatMap(Int.init) ?? 0) >= 1)
        // Same app, access grant with control: no pacing (only the general rate limit, 20 tokens in the bucket)
        for _ in 0 ..< 12 {
            #expect(await d.process(request("GET", "/api/v2/view/image", token: "control"), loopback).status == 200)
        }
        // MCP unchanged: still an image with role read
        let e = await MCPClient(d).tool("get_view_image", [:])
        #expect(e["result"]?["structuredContent"]?["mime"]?.text == "image/png")
    }
}
