import CineviaMCP
import CineviaProtocol
import Foundation
import Testing
@testable import CineviaControl

/// Build 12 (Engine task 47): move_focus and the frames in get_view.
@MainActor
@Suite("Focus: move and frames")
struct FocusTests {
    @Test("move_focus: REST and MCP, answer with direction/focus/moved, unknown direction 400")
    func move() async throws {
        let d = try Probe.service()
        let a = await d.process(request("POST", "/api/v2/view/focus", json: ["direction": "down"]), loopback)
        #expect(a.status == 200)
        let j = a.json
        #expect(j["direction"]?.text == "down")
        #expect(j["method"]?.text == "order")
        #expect(j["moved"]?.bool == true)
        let first = j["focus"]?.text
        #expect(first != nil)
        let b = await d.process(request("POST", "/api/v2/view/focus", json: ["direction": "up"]), loopback).json
        #expect(b["before"]?.text == first)
        #expect(await d.process(request("POST", "/api/v2/view/focus", json: ["direction": "sideways"]), loopback).status == 400)
        #expect(await d.process(request("POST", "/api/v2/view/focus", json: [:]), loopback).status == 400)
        let m = await MCPClient(d).tool("move_focus", ["direction": "right"])
        #expect(m["result"]?["structuredContent"]?["direction"]?.text == "right")
    }

    @Test("Frames: the neighbor lies in the direction, crosswise overlapping ones come first, at the edge there is none")
    func neighbor() {
        func r(_ x: Double, _ y: Double) -> ViewState.ViewFrame { .init(x: x, y: y, width: 100, height: 50) }
        let raster: [(String, ViewState.ViewFrame)] = [("a", r(0, 0)), ("b", r(120, 0)), ("c", r(240, 0)), ("d", r(0, 70)), ("e", r(120, 70)),
                                                   ("far", r(400, 300))]
        let b = raster[1].1
        let rest = raster.filter { $0.0 != "b" }
        #expect(b.neighbor("left", under: rest) == "a")
        #expect(b.neighbor("right", under: rest) == "c")
        #expect(b.neighbor("down", under: rest) == "e")
        #expect(b.neighbor("up", under: rest) == nil)
        #expect(raster[0].1.neighbor("left", under: raster.filter { $0.0 != "a" }) == nil)
        // Nothing overlaps crosswise: then the nearest one in the direction
        #expect(raster[4].1.neighbor("down", under: rest) == "far")
        #expect(b.neighbor("across", under: rest) == nil)
    }

    @Test("get_view: focus_frame, window_width and frame per element are extra fields; when they are missing nothing else is")
    func fields() throws {
        var v = ViewState(display: "x", revealed: [], focus: "a", elements: [.init(id: "a", kind: "button", text: "A")], width: 10, height: 10)
        let without = try JSONValue.off(v)
        #expect(without["focus_frame"] == nil)
        #expect(without["elements"]?.list?.first?["frame"] == nil)
        v.focusFrame = .init(x: 1.26, y: 2, width: 3, height: 4)
        v.windowWidth = 1920
        v.elements[0].frame = v.focusFrame
        let with = try JSONValue.off(v)
        #expect(with["focus_frame"]?["x"]?.number == 1.3)
        #expect(with["window_width"]?.number == 1920)
        #expect(with["elements"]?.list?.first?["frame"]?["height"]?.number == 4)
    }
}
